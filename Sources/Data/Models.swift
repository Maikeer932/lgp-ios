import Foundation

struct AuthRequest: Encodable {
    let username: String
    let pw: String

    enum CodingKeys: String, CodingKey {
        case username = "Username"
        case pw = "Pw"
    }
}

struct EmbyUser: Codable, Equatable, Sendable {
    var id: String = ""
    var name: String = ""

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
    }

    init(id: String = "", name: String = "") {
        self.id = id
        self.name = name
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
    }
}

struct AuthResponse: Codable, Equatable, Sendable {
    var accessToken: String = ""
    var user: EmbyUser = EmbyUser()

    enum CodingKeys: String, CodingKey {
        case accessToken = "AccessToken"
        case user = "User"
    }

    init(accessToken: String = "", user: EmbyUser = EmbyUser()) {
        self.accessToken = accessToken
        self.user = user
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = (try? c.decode(String.self, forKey: .accessToken)) ?? ""
        user = (try? c.decode(EmbyUser.self, forKey: .user)) ?? EmbyUser()
    }
}

struct ItemsResponse: Codable, Equatable, Sendable {
    var items: [EmbyItem] = []
    var totalRecordCount: Int = 0

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }

    init(items: [EmbyItem] = [], totalRecordCount: Int = 0) {
        self.items = items
        self.totalRecordCount = totalRecordCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decode([EmbyItem].self, forKey: .items)) ?? []
        totalRecordCount = (try? c.decode(Int.self, forKey: .totalRecordCount)) ?? items.count
    }
}

struct LibraryItemCounts: Codable, Equatable, Sendable {
    var movieCount: Int = 0
    var seriesCount: Int = 0
    var episodeCount: Int = 0

    enum CodingKeys: String, CodingKey {
        case movieCount = "MovieCount"
        case seriesCount = "SeriesCount"
        case episodeCount = "EpisodeCount"
    }

    init(movieCount: Int = 0, seriesCount: Int = 0, episodeCount: Int = 0) {
        self.movieCount = movieCount
        self.seriesCount = seriesCount
        self.episodeCount = episodeCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        movieCount = (try? c.decode(Int.self, forKey: .movieCount)) ?? 0
        seriesCount = (try? c.decode(Int.self, forKey: .seriesCount)) ?? 0
        episodeCount = (try? c.decode(Int.self, forKey: .episodeCount)) ?? 0
    }
}

struct LibraryProbeSnapshot: Equatable {
    var movieCount: Int = 0
    var seriesCount: Int = 0
    var episodeCount: Int = 0
    var latestItemId: String = ""

    var fingerprint: String {
        "\(movieCount):\(seriesCount):\(episodeCount):\(latestItemId)"
    }
}

struct SystemPublicInfo: Codable, Equatable, Sendable {
    var serverName: String = ""
    var version: String = ""
    var productName: String = ""
    var id: String = ""

    enum CodingKeys: String, CodingKey {
        case serverName = "ServerName"
        case version = "Version"
        case productName = "ProductName"
        case id = "Id"
    }

    var detectedServerType: String {
        if productName.range(of: "jellyfin", options: .caseInsensitive) != nil {
            return "jellyfin"
        }
        return "emby"
    }

    init(serverName: String = "", version: String = "", productName: String = "", id: String = "") {
        self.serverName = serverName
        self.version = version
        self.productName = productName
        self.id = id
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serverName = (try? c.decode(String.self, forKey: .serverName)) ?? ""
        version = (try? c.decode(String.self, forKey: .version)) ?? ""
        productName = (try? c.decode(String.self, forKey: .productName)) ?? ""
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
    }
}

struct EmbyChapter: Codable, Equatable, Sendable {
    var startPositionTicks: Int64 = 0
    var name: String? = nil
    var markerType: String? = nil

    enum CodingKeys: String, CodingKey {
        case startPositionTicks = "StartPositionTicks"
        case name = "Name"
        case markerType = "MarkerType"
    }

    init(startPositionTicks: Int64 = 0, name: String? = nil, markerType: String? = nil) {
        self.startPositionTicks = startPositionTicks
        self.name = name
        self.markerType = markerType
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startPositionTicks = (try? c.decode(Int64.self, forKey: .startPositionTicks)) ?? 0
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        markerType = try? c.decodeIfPresent(String.self, forKey: .markerType)
    }
}

struct EmbyNameId: Codable, Equatable, Identifiable, Sendable {
    var id: String = ""
    var name: String = ""

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
    }

    init(id: String = "", name: String = "") {
        self.id = id
        self.name = name
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
    }
}

struct EmbyPerson: Codable, Equatable, Identifiable, Sendable {
    var id: String = ""
    var name: String = ""
    var role: String? = nil
    var type: String? = nil
    var primaryImageTag: String? = nil

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case role = "Role"
        case type = "Type"
        case primaryImageTag = "PrimaryImageTag"
    }

    init(id: String = "", name: String = "", role: String? = nil, type: String? = nil, primaryImageTag: String? = nil) {
        self.id = id
        self.name = name
        self.role = role
        self.type = type
        self.primaryImageTag = primaryImageTag
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        role = try? c.decodeIfPresent(String.self, forKey: .role)
        type = try? c.decodeIfPresent(String.self, forKey: .type)
        primaryImageTag = try? c.decodeIfPresent(String.self, forKey: .primaryImageTag)
    }
}

struct UserData: Codable, Equatable, Sendable {
    var playbackPositionTicks: Int64 = 0
    var played: Bool = false
    var isFavorite: Bool = false

    enum CodingKeys: String, CodingKey {
        case playbackPositionTicks = "PlaybackPositionTicks"
        case played = "Played"
        case isFavorite = "IsFavorite"
    }

    init(playbackPositionTicks: Int64 = 0, played: Bool = false, isFavorite: Bool = false) {
        self.playbackPositionTicks = playbackPositionTicks
        self.played = played
        self.isFavorite = isFavorite
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        playbackPositionTicks = (try? c.decode(Int64.self, forKey: .playbackPositionTicks)) ?? 0
        played = (try? c.decode(Bool.self, forKey: .played)) ?? false
        isFavorite = (try? c.decode(Bool.self, forKey: .isFavorite)) ?? false
    }
}

struct MediaStream: Codable, Equatable, Sendable {
    var type: String = ""
    var index: Int = 0
    var codec: String? = nil
    var language: String? = nil
    var title: String? = nil
    var displayTitle: String? = nil
    var width: Int? = nil
    var height: Int? = nil
    var videoRange: String? = nil
    var videoRangeType: String? = nil
    var averageFrameRate: Double? = nil
    var realFrameRate: Double? = nil
    var isExternal: Bool = false
    var isDefault: Bool = false
    var deliveryUrl: String? = nil

    enum CodingKeys: String, CodingKey {
        case type = "Type"
        case index = "Index"
        case codec = "Codec"
        case language = "Language"
        case title = "Title"
        case displayTitle = "DisplayTitle"
        case width = "Width"
        case height = "Height"
        case videoRange = "VideoRange"
        case videoRangeType = "VideoRangeType"
        case averageFrameRate = "AverageFrameRate"
        case realFrameRate = "RealFrameRate"
        case isExternal = "IsExternal"
        case isDefault = "IsDefault"
        case deliveryUrl = "DeliveryUrl"
    }

    init(
        type: String = "",
        index: Int = 0,
        codec: String? = nil,
        language: String? = nil,
        title: String? = nil,
        displayTitle: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        videoRange: String? = nil,
        videoRangeType: String? = nil,
        averageFrameRate: Double? = nil,
        realFrameRate: Double? = nil,
        isExternal: Bool = false,
        isDefault: Bool = false,
        deliveryUrl: String? = nil
    ) {
        self.type = type
        self.index = index
        self.codec = codec
        self.language = language
        self.title = title
        self.displayTitle = displayTitle
        self.width = width
        self.height = height
        self.videoRange = videoRange
        self.videoRangeType = videoRangeType
        self.averageFrameRate = averageFrameRate
        self.realFrameRate = realFrameRate
        self.isExternal = isExternal
        self.isDefault = isDefault
        self.deliveryUrl = deliveryUrl
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? c.decode(String.self, forKey: .type)) ?? ""
        index = (try? c.decode(Int.self, forKey: .index)) ?? 0
        codec = try? c.decodeIfPresent(String.self, forKey: .codec)
        language = try? c.decodeIfPresent(String.self, forKey: .language)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        displayTitle = try? c.decodeIfPresent(String.self, forKey: .displayTitle)
        width = try? c.decodeIfPresent(Int.self, forKey: .width)
        height = try? c.decodeIfPresent(Int.self, forKey: .height)
        videoRange = try? c.decodeIfPresent(String.self, forKey: .videoRange)
        videoRangeType = try? c.decodeIfPresent(String.self, forKey: .videoRangeType)
        averageFrameRate = try? c.decodeIfPresent(Double.self, forKey: .averageFrameRate)
        realFrameRate = try? c.decodeIfPresent(Double.self, forKey: .realFrameRate)
        isExternal = (try? c.decode(Bool.self, forKey: .isExternal)) ?? false
        isDefault = (try? c.decode(Bool.self, forKey: .isDefault)) ?? false
        deliveryUrl = try? c.decodeIfPresent(String.self, forKey: .deliveryUrl)
    }
}

struct MediaSource: Codable, Equatable, Identifiable, Sendable {
    var id: String = ""
    var name: String? = nil
    var path: String? = nil
    var container: String? = nil
    var size: Int64? = nil
    var bitrate: Int64? = nil
    var supportsDirectPlay: Bool = true
    var supportsDirectStream: Bool = true
    var supportsTranscoding: Bool = false
    var directStreamUrl: String? = nil
    var transcodingUrl: String? = nil
    var runTimeTicks: Int64? = nil
    var mediaStreams: [MediaStream] = []

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case path = "Path"
        case container = "Container"
        case size = "Size"
        case bitrate = "Bitrate"
        case supportsDirectPlay = "SupportsDirectPlay"
        case supportsDirectStream = "SupportsDirectStream"
        case supportsTranscoding = "SupportsTranscoding"
        case directStreamUrl = "DirectStreamUrl"
        case transcodingUrl = "TranscodingUrl"
        case runTimeTicks = "RunTimeTicks"
        case mediaStreams = "MediaStreams"
    }

    init(
        id: String = "",
        name: String? = nil,
        path: String? = nil,
        container: String? = nil,
        size: Int64? = nil,
        bitrate: Int64? = nil,
        supportsDirectPlay: Bool = true,
        supportsDirectStream: Bool = true,
        supportsTranscoding: Bool = false,
        directStreamUrl: String? = nil,
        transcodingUrl: String? = nil,
        runTimeTicks: Int64? = nil,
        mediaStreams: [MediaStream] = []
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.container = container
        self.size = size
        self.bitrate = bitrate
        self.supportsDirectPlay = supportsDirectPlay
        self.supportsDirectStream = supportsDirectStream
        self.supportsTranscoding = supportsTranscoding
        self.directStreamUrl = directStreamUrl
        self.transcodingUrl = transcodingUrl
        self.runTimeTicks = runTimeTicks
        self.mediaStreams = mediaStreams
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        path = try? c.decodeIfPresent(String.self, forKey: .path)
        container = try? c.decodeIfPresent(String.self, forKey: .container)
        size = try? c.decodeIfPresent(Int64.self, forKey: .size)
        bitrate = try? c.decodeIfPresent(Int64.self, forKey: .bitrate)
        supportsDirectPlay = (try? c.decode(Bool.self, forKey: .supportsDirectPlay)) ?? true
        supportsDirectStream = (try? c.decode(Bool.self, forKey: .supportsDirectStream)) ?? true
        supportsTranscoding = (try? c.decode(Bool.self, forKey: .supportsTranscoding)) ?? false
        directStreamUrl = try? c.decodeIfPresent(String.self, forKey: .directStreamUrl)
        transcodingUrl = try? c.decodeIfPresent(String.self, forKey: .transcodingUrl)
        runTimeTicks = try? c.decodeIfPresent(Int64.self, forKey: .runTimeTicks)
        mediaStreams = (try? c.decode([MediaStream].self, forKey: .mediaStreams)) ?? []
    }

    func displayLabel(index: Int = 0) -> String {
        let video = mediaStreams.first { $0.type.caseInsensitiveCompare("Video") == .orderedSame }
        let res: String?
        if (video?.width ?? 0) >= 3800 || (video?.height ?? 0) >= 2100 {
            res = "4K"
        } else if (video?.height ?? 0) >= 1000 {
            res = "1080P"
        } else if (video?.height ?? 0) >= 700 {
            res = "720P"
        } else {
            res = nil
        }

        let bitrateStr: String? = bitrate.flatMap { $0 > 0 ? String(format: "%.1fM", Double($0) / 1_000_000.0) : nil }
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let baseName: String
        if !trimmedName.isEmpty {
            baseName = trimmedName
        } else if let path {
            let fileName = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
            if let dot = fileName.lastIndex(of: ".") {
                baseName = String(fileName[..<dot]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                baseName = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else {
            baseName = ""
        }

        var tags: [String] = []
        for candidate in [res, video?.codec?.uppercased(), bitrateStr, container?.uppercased()] {
            if let c = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty, !tags.contains(c) {
                tags.append(c)
            }
        }
        let suffix = tags.joined(separator: " · ")
        if !baseName.isEmpty && !suffix.isEmpty {
            return "\(baseName) (\(suffix))"
        } else if !baseName.isEmpty {
            return baseName
        } else if !suffix.isEmpty {
            return suffix
        } else {
            return "版本 #\(index + 1)"
        }
    }
}

struct EmbyItem: Codable, Equatable, Identifiable, Sendable {
    var id: String = ""
    var name: String = ""
    var originalTitle: String? = nil
    var type: String = ""
    var collectionType: String? = nil
    var isFolder: Bool = false
    var seriesId: String? = nil
    var seriesName: String? = nil
    var seriesPrimaryImageTag: String? = nil
    var parentIndexNumber: Int? = nil
    var indexNumber: Int? = nil
    var runTimeTicks: Int64? = nil
    var productionYear: Int? = nil
    var premiereDate: String? = nil
    var communityRating: Double? = nil
    var criticRating: Double? = nil
    var officialRating: String? = nil
    var primaryImageAspectRatio: Double? = nil
    var overview: String? = nil
    var genres: [String] = []
    var studios: [EmbyNameId] = []
    var people: [EmbyPerson] = []
    var tags: [String] = []
    var taglines: [String] = []
    var providerIds: [String: String] = [:]
    var userData: UserData? = nil
    var imageTags: [String: String] = [:]
    var backdropImageTags: [String] = []
    var mediaSources: [MediaSource] = []
    var mediaStreams: [MediaStream] = []
    var chapters: [EmbyChapter] = []

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case originalTitle = "OriginalTitle"
        case type = "Type"
        case collectionType = "CollectionType"
        case isFolder = "IsFolder"
        case seriesId = "SeriesId"
        case seriesName = "SeriesName"
        case seriesPrimaryImageTag = "SeriesPrimaryImageTag"
        case parentIndexNumber = "ParentIndexNumber"
        case indexNumber = "IndexNumber"
        case runTimeTicks = "RunTimeTicks"
        case productionYear = "ProductionYear"
        case premiereDate = "PremiereDate"
        case communityRating = "CommunityRating"
        case criticRating = "CriticRating"
        case officialRating = "OfficialRating"
        case primaryImageAspectRatio = "PrimaryImageAspectRatio"
        case overview = "Overview"
        case genres = "Genres"
        case studios = "Studios"
        case people = "People"
        case tags = "Tags"
        case taglines = "Taglines"
        case providerIds = "ProviderIds"
        case userData = "UserData"
        case imageTags = "ImageTags"
        case backdropImageTags = "BackdropImageTags"
        case mediaSources = "MediaSources"
        case mediaStreams = "MediaStreams"
        case chapters = "Chapters"
    }

    var isPlayableMedia: Bool {
        let lower = type.lowercased()
        return !mediaSources.isEmpty && (lower == "movie" || lower == "episode" || lower == "video")
    }

    init(
        id: String = "",
        name: String = "",
        originalTitle: String? = nil,
        type: String = "",
        collectionType: String? = nil,
        isFolder: Bool = false,
        seriesId: String? = nil,
        seriesName: String? = nil,
        seriesPrimaryImageTag: String? = nil,
        parentIndexNumber: Int? = nil,
        indexNumber: Int? = nil,
        runTimeTicks: Int64? = nil,
        productionYear: Int? = nil,
        premiereDate: String? = nil,
        communityRating: Double? = nil,
        criticRating: Double? = nil,
        officialRating: String? = nil,
        primaryImageAspectRatio: Double? = nil,
        overview: String? = nil,
        genres: [String] = [],
        studios: [EmbyNameId] = [],
        people: [EmbyPerson] = [],
        tags: [String] = [],
        taglines: [String] = [],
        providerIds: [String: String] = [:],
        userData: UserData? = nil,
        imageTags: [String: String] = [:],
        backdropImageTags: [String] = [],
        mediaSources: [MediaSource] = [],
        mediaStreams: [MediaStream] = [],
        chapters: [EmbyChapter] = []
    ) {
        self.id = id
        self.name = name
        self.originalTitle = originalTitle
        self.type = type
        self.collectionType = collectionType
        self.isFolder = isFolder
        self.seriesId = seriesId
        self.seriesName = seriesName
        self.seriesPrimaryImageTag = seriesPrimaryImageTag
        self.parentIndexNumber = parentIndexNumber
        self.indexNumber = indexNumber
        self.runTimeTicks = runTimeTicks
        self.productionYear = productionYear
        self.premiereDate = premiereDate
        self.communityRating = communityRating
        self.criticRating = criticRating
        self.officialRating = officialRating
        self.primaryImageAspectRatio = primaryImageAspectRatio
        self.overview = overview
        self.genres = genres
        self.studios = studios
        self.people = people
        self.tags = tags
        self.taglines = taglines
        self.providerIds = providerIds
        self.userData = userData
        self.imageTags = imageTags
        self.backdropImageTags = backdropImageTags
        self.mediaSources = mediaSources
        self.mediaStreams = mediaStreams
        self.chapters = chapters
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        originalTitle = try? c.decodeIfPresent(String.self, forKey: .originalTitle)
        type = (try? c.decode(String.self, forKey: .type)) ?? ""
        collectionType = try? c.decodeIfPresent(String.self, forKey: .collectionType)
        isFolder = (try? c.decode(Bool.self, forKey: .isFolder)) ?? false
        seriesId = try? c.decodeIfPresent(String.self, forKey: .seriesId)
        seriesName = try? c.decodeIfPresent(String.self, forKey: .seriesName)
        seriesPrimaryImageTag = try? c.decodeIfPresent(String.self, forKey: .seriesPrimaryImageTag)
        parentIndexNumber = try? c.decodeIfPresent(Int.self, forKey: .parentIndexNumber)
        indexNumber = try? c.decodeIfPresent(Int.self, forKey: .indexNumber)
        runTimeTicks = try? c.decodeIfPresent(Int64.self, forKey: .runTimeTicks)
        productionYear = try? c.decodeIfPresent(Int.self, forKey: .productionYear)
        premiereDate = try? c.decodeIfPresent(String.self, forKey: .premiereDate)
        communityRating = try? c.decodeIfPresent(Double.self, forKey: .communityRating)
        criticRating = try? c.decodeIfPresent(Double.self, forKey: .criticRating)
        officialRating = try? c.decodeIfPresent(String.self, forKey: .officialRating)
        primaryImageAspectRatio = try? c.decodeIfPresent(Double.self, forKey: .primaryImageAspectRatio)
        overview = try? c.decodeIfPresent(String.self, forKey: .overview)
        genres = (try? c.decode([String].self, forKey: .genres)) ?? []
        studios = (try? c.decode([EmbyNameId].self, forKey: .studios)) ?? []
        people = (try? c.decode([EmbyPerson].self, forKey: .people)) ?? []
        tags = (try? c.decode([String].self, forKey: .tags)) ?? []
        taglines = (try? c.decode([String].self, forKey: .taglines)) ?? []
        providerIds = (try? c.decode([String: String].self, forKey: .providerIds)) ?? [:]
        userData = try? c.decodeIfPresent(UserData.self, forKey: .userData)
        imageTags = (try? c.decode([String: String].self, forKey: .imageTags)) ?? [:]
        backdropImageTags = (try? c.decode([String].self, forKey: .backdropImageTags)) ?? []
        mediaSources = (try? c.decode([MediaSource].self, forKey: .mediaSources)) ?? []
        mediaStreams = (try? c.decode([MediaStream].self, forKey: .mediaStreams)) ?? []
        chapters = (try? c.decode([EmbyChapter].self, forKey: .chapters)) ?? []
    }
}

struct SearchHintsResponse: Codable, Equatable, Sendable {
    var searchHints: [SearchHint] = []
    var totalRecordCount: Int = 0

    enum CodingKeys: String, CodingKey {
        case searchHints = "SearchHints"
        case totalRecordCount = "TotalRecordCount"
    }

    init(searchHints: [SearchHint] = [], totalRecordCount: Int = 0) {
        self.searchHints = searchHints
        self.totalRecordCount = totalRecordCount
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        searchHints = (try? c.decode([SearchHint].self, forKey: .searchHints)) ?? []
        totalRecordCount = (try? c.decode(Int.self, forKey: .totalRecordCount)) ?? searchHints.count
    }
}

struct SearchHint: Codable, Equatable, Identifiable, Sendable {
    var itemId: String = ""
    var id: String = ""
    var name: String = ""
    var type: String = ""
    var isFolder: Bool = false
    var seriesId: String? = nil
    var series: String? = nil
    var runTimeTicks: Int64? = nil
    var productionYear: Int? = nil
    var primaryImageTag: String? = nil

    enum CodingKeys: String, CodingKey {
        case itemId = "ItemId"
        case id = "Id"
        case name = "Name"
        case type = "Type"
        case isFolder = "IsFolder"
        case seriesId = "SeriesId"
        case series = "Series"
        case runTimeTicks = "RunTimeTicks"
        case productionYear = "ProductionYear"
        case primaryImageTag = "PrimaryImageTag"
    }

    var resolvedId: String {
        let trimmed = itemId.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }

    init(
        itemId: String = "",
        id: String = "",
        name: String = "",
        type: String = "",
        isFolder: Bool = false,
        seriesId: String? = nil,
        series: String? = nil,
        runTimeTicks: Int64? = nil,
        productionYear: Int? = nil,
        primaryImageTag: String? = nil
    ) {
        self.itemId = itemId
        self.id = id
        self.name = name
        self.type = type
        self.isFolder = isFolder
        self.seriesId = seriesId
        self.series = series
        self.runTimeTicks = runTimeTicks
        self.productionYear = productionYear
        self.primaryImageTag = primaryImageTag
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemId = (try? c.decode(String.self, forKey: .itemId)) ?? ""
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        type = (try? c.decode(String.self, forKey: .type)) ?? ""
        isFolder = (try? c.decode(Bool.self, forKey: .isFolder)) ?? false
        seriesId = try? c.decodeIfPresent(String.self, forKey: .seriesId)
        series = try? c.decodeIfPresent(String.self, forKey: .series)
        runTimeTicks = try? c.decodeIfPresent(Int64.self, forKey: .runTimeTicks)
        productionYear = try? c.decodeIfPresent(Int.self, forKey: .productionYear)
        primaryImageTag = try? c.decodeIfPresent(String.self, forKey: .primaryImageTag)
    }
}

struct PlaybackInfoResponse: Codable, Equatable, Sendable {
    var mediaSources: [MediaSource] = []
    var playSessionId: String = ""

    enum CodingKeys: String, CodingKey {
        case mediaSources = "MediaSources"
        case playSessionId = "PlaySessionId"
    }

    init(mediaSources: [MediaSource] = [], playSessionId: String = "") {
        self.mediaSources = mediaSources
        self.playSessionId = playSessionId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mediaSources = (try? c.decode([MediaSource].self, forKey: .mediaSources)) ?? []
        playSessionId = (try? c.decode(String.self, forKey: .playSessionId)) ?? ""
    }
}

struct PlaybackReportRequest: Encodable, Equatable {
    let itemId: String
    let mediaSourceId: String
    let playSessionId: String
    let positionTicks: Int64
    var isPaused: Bool = false

    enum CodingKeys: String, CodingKey {
        case itemId = "ItemId"
        case mediaSourceId = "MediaSourceId"
        case playSessionId = "PlaySessionId"
        case positionTicks = "PositionTicks"
        case isPaused = "IsPaused"
    }
}

struct ErrorDetailResponse: Decodable {
    let detail: String?
    let message: String?
    let lowerMessage: String?

    enum CodingKeys: String, CodingKey {
        case detail = "detail"
        case message = "Message"
        case lowerMessage = "message"
    }
}

struct ExternalSubtitleSpec: Equatable {
    let url: String
    let title: String
    let language: String?
}
