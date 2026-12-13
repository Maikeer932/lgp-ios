import Foundation

enum ItemDestination: Equatable, Hashable {
    case detail(itemId: String)
    case series(seriesId: String, title: String)
    case listView(parentId: String, title: String, listMode: String)
}

enum CategoryListMode {
    static let movies = "movies"
    static let boxsets = "boxsets"
    static let tvshows = "tvshows"
    static let mixed = "mixed"
    static let boxsetChildren = "boxset_children"
    static let folder = "folder"
    static let genre = "genre"
    static let studio = "studio"
    static let personMovies = "person_movies"

    static func fromCollectionType(_ collectionType: String?) -> String {
        switch collectionType?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "movies": return movies
        case "boxsets": return boxsets
        case "tvshows": return tvshows
        default: return mixed
        }
    }
}

enum HomeRowQueryKind: Equatable {
    case latest
    case tvshows
    case mixedRecursive
}

enum HomeRowQueryPolicy {
    private static let nonGenericFolderTypes: Set<String> = ["boxset", "series", "season"]

    static func resolveKind(collectionType: String?) -> HomeRowQueryKind {
        switch collectionType?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "movies", "boxsets": return .latest
        case "tvshows": return .tvshows
        default: return .mixedRecursive
        }
    }

    static func isGenericFolder(_ item: EmbyItem) -> Bool {
        guard item.isFolder else { return false }
        return !nonGenericFolderTypes.contains(item.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func isMajorityGenericFolders(_ items: [EmbyItem]) -> Bool {
        guard !items.isEmpty else { return false }
        let folderCount = items.filter { isGenericFolder($0) }.count
        return folderCount * 2 > items.count
    }

    static func buildMixedHomeQueryParams(parentId: String, limit: Int = 16) -> [(String, String)] {
        [
            ("ParentId", parentId),
            ("Recursive", "true"),
            ("IncludeItemTypes", "Movie,Series"),
            ("SortBy", "DateCreated"),
            ("SortOrder", "Descending"),
            ("Limit", String(max(limit, 1))),
            ("Fields", "PrimaryImageAspectRatio"),
            ("EnableImageTypes", "Primary,Thumb"),
            ("ImageTypeLimit", "1"),
            ("EnableTotalRecordCount", "false"),
        ]
    }
}

enum ItemNavigator {
    static func route(_ item: EmbyItem) -> ItemDestination {
        route(
            type: item.type,
            id: item.id,
            name: item.name,
            isFolder: item.isFolder,
            seriesId: item.seriesId,
            seriesName: item.seriesName
        )
    }

    static func route(_ hint: SearchHint) -> ItemDestination {
        route(
            type: hint.type,
            id: hint.resolvedId,
            name: hint.name,
            isFolder: hint.isFolder,
            seriesId: hint.seriesId,
            seriesName: hint.series
        )
    }

    static func route(
        type: String,
        id: String,
        name: String,
        isFolder: Bool = false,
        seriesId: String? = nil,
        seriesName: String? = nil
    ) -> ItemDestination {
        switch type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "movie", "episode", "video":
            return .detail(itemId: id)
        case "boxset":
            return .listView(parentId: id, title: name, listMode: CategoryListMode.boxsetChildren)
        case "series":
            return .series(seriesId: id, title: name)
        case "season":
            let sid = seriesId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !sid.isEmpty {
                let sName = (seriesName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? seriesName! : name
                return .series(seriesId: sid, title: sName)
            }
            return .listView(parentId: id, title: name, listMode: CategoryListMode.folder)
        default:
            if isFolder {
                return .listView(parentId: id, title: name, listMode: CategoryListMode.folder)
            }
            return .detail(itemId: id)
        }
    }
}

enum CategorySortOption: String, CaseIterable, Identifiable {
    case dateCreated = "DATE_CREATED"
    case title = "TITLE"
    case imdbRating = "IMDB_RATING"
    case criticRating = "CRITIC_RATING"
    case productionYear = "PRODUCTION_YEAR"
    case premiereDate = "PREMIERE_DATE"
    case officialRating = "OFFICIAL_RATING"
    case datePlayed = "DATE_PLAYED"
    case runtime = "RUNTIME"
    case bitrate = "BITRATE"
    case size = "SIZE"
    case random = "RANDOM"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dateCreated: return "加入日期"
        case .title: return "标题"
        case .imdbRating: return "IMDb评分"
        case .criticRating: return "影评人评分"
        case .productionYear: return "出品年份"
        case .premiereDate: return "首映日期"
        case .officialRating: return "官方评级"
        case .datePlayed: return "播放日期"
        case .runtime: return "播放时长"
        case .bitrate: return "比特率"
        case .size: return "大小"
        case .random: return "随机"
        }
    }

    var sortBy: String {
        switch self {
        case .dateCreated: return "DateCreated"
        case .title: return "SortName"
        case .imdbRating: return "CommunityRating"
        case .criticRating: return "CriticRating"
        case .productionYear: return "ProductionYear,SortName"
        case .premiereDate: return "PremiereDate,SortName"
        case .officialRating: return "OfficialRating,SortName"
        case .datePlayed: return "DatePlayed"
        case .runtime: return "Runtime"
        case .bitrate: return "Bitrate"
        case .size: return "Size"
        case .random: return "Random"
        }
    }

    var defaultDescending: Bool {
        switch self {
        case .title, .officialRating: return false
        default: return true
        }
    }

    var supportsOrderToggle: Bool {
        self != .random
    }

    func sortOrderParam(descending: Bool) -> String {
        descending ? "Descending" : "Ascending"
    }
}

enum CategoryQueryBuilder {
    static func buildQueryParams(
        parentId: String,
        listMode: String,
        startIndex: Int,
        limit: Int = 50,
        sortBy: String? = nil,
        sortOrder: String? = nil
    ) -> [String: String] {
        var params: [String: String] = [:]
        let safeStart = max(startIndex, 0)
        let normalizedMode = listMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let effectiveSortBy = (sortBy?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? sortBy! : "DateCreated"
        let effectiveSortOrder = (sortOrder?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) ? sortOrder! : "Descending"

        if ![CategoryListMode.genre, CategoryListMode.studio, CategoryListMode.personMovies].contains(normalizedMode) {
            params["ParentId"] = parentId
        }
        params["StartIndex"] = String(safeStart)
        params["Limit"] = String(max(limit, 1))
        params["Fields"] = "PrimaryImageAspectRatio"
        params["EnableImageTypes"] = "Primary,Thumb"
        params["ImageTypeLimit"] = "1"
        if safeStart > 0 {
            params["EnableTotalRecordCount"] = "false"
        }

        func applySort() {
            params["SortBy"] = effectiveSortBy
            if effectiveSortBy.caseInsensitiveCompare("Random") != .orderedSame {
                params["SortOrder"] = effectiveSortOrder
            }
        }

        switch normalizedMode {
        case CategoryListMode.boxsets:
            if let sortBy, !sortBy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                applySort()
            }
        case CategoryListMode.tvshows:
            params["Recursive"] = "true"
            params["IncludeItemTypes"] = "Series"
            applySort()
        case CategoryListMode.mixed:
            params["Recursive"] = "true"
            params["IncludeItemTypes"] = "Movie,Series"
            applySort()
        case CategoryListMode.boxsetChildren:
            params["Recursive"] = "true"
            params["IncludeItemTypes"] = "Movie,Episode,Video"
            applySort()
        case CategoryListMode.folder:
            if let sortBy, !sortBy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                applySort()
            }
        case CategoryListMode.genre:
            params["Recursive"] = "true"
            params["IncludeItemTypes"] = "Movie"
            params["Genres"] = parentId
            applySort()
        case CategoryListMode.studio:
            params["Recursive"] = "true"
            params["IncludeItemTypes"] = "Movie"
            params["Studios"] = parentId
            applySort()
        case CategoryListMode.personMovies:
            params["Recursive"] = "true"
            params["IncludeItemTypes"] = "Movie,Series"
            params["PersonIds"] = parentId
            applySort()
        default:
            applySort()
            params["Recursive"] = "true"
            params["IncludeItemTypes"] = "Movie"
        }
        return params
    }
}

enum TvShowsHomeMerger {
    static func mergeLatest(_ items: [EmbyItem]) -> [EmbyItem] {
        var result: [EmbyItem] = []
        var indexBySeriesId: [String: Int] = [:]

        for item in items {
            let typeLower = item.type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if typeLower == "series" {
                let sid = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !sid.isEmpty else { continue }
                if let existingIdx = indexBySeriesId[sid] {
                    result[existingIdx] = item
                } else {
                    indexBySeriesId[sid] = result.count
                    result.append(item)
                }
            } else if typeLower == "episode" || typeLower == "season" {
                let sid = item.seriesId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !sid.isEmpty, indexBySeriesId[sid] == nil else { continue }
                let tags: [String: String] = item.seriesPrimaryImageTag
                    .flatMap { $0.isEmpty ? nil : ["Primary": $0] } ?? [:]
                let name = (item.seriesName?.isEmpty == false) ? item.seriesName! : item.name
                let merged = EmbyItem(id: sid, name: name, type: "Series", imageTags: tags)
                indexBySeriesId[sid] = result.count
                result.append(merged)
            } else {
                let key = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
                if !key.isEmpty && indexBySeriesId[key] == nil {
                    indexBySeriesId[key] = result.count
                    result.append(item)
                }
            }
        }
        return result
    }
}

enum EpisodeNavigation {
    static func sortEpisodes(_ episodes: [EmbyItem]) -> [EmbyItem] {
        episodes.sorted { a, b in
            let sA = a.parentIndexNumber ?? 1
            let sB = b.parentIndexNumber ?? 1
            if sA != sB { return sA < sB }
            let eA = a.indexNumber ?? Int.max
            let eB = b.indexNumber ?? Int.max
            if eA != eB { return eA < eB }
            if a.name != b.name { return a.name < b.name }
            return a.id < b.id
        }
    }

    static func findNextEpisode(in episodes: [EmbyItem], currentEpisodeId: String) -> EmbyItem? {
        guard !currentEpisodeId.isEmpty else { return nil }
        let sorted = sortEpisodes(episodes)
        guard let idx = sorted.firstIndex(where: { $0.id == currentEpisodeId }),
              idx + 1 < sorted.count else { return nil }
        return sorted[idx + 1]
    }
}

enum SeriesPlayActionKind: Equatable {
    case `continue`
    case playFirst
    case replayFirst
}

struct SeriesPrimaryAction: Equatable {
    let episode: EmbyItem
    let kind: SeriesPlayActionKind
    let label: String
}

enum SeriesEpisodePickerPolicy {
    static func resolvePrimaryAction(_ episodes: [EmbyItem]) -> SeriesPrimaryAction? {
        guard !episodes.isEmpty else { return nil }
        let sorted = EpisodeNavigation.sortEpisodes(episodes)

        if let inProgress = sorted.last(where: { ep in
            ep.userData?.played != true && (ep.userData?.playbackPositionTicks ?? 0) >= TimeTicks.ticksPerSecond
        }) {
            let ordinal = (sorted.firstIndex(of: inProgress) ?? 0) + 1
            return SeriesPrimaryAction(
                episode: inProgress,
                kind: .continue,
                label: "继续播放 \(formatEpisodeNumberLabel(inProgress, fallbackOrdinal: ordinal))"
            )
        }

        if sorted.allSatisfy({ $0.userData?.played == true }) {
            let first = sorted[0]
            return SeriesPrimaryAction(
                episode: first,
                kind: .replayFirst,
                label: "重新播放 \(formatEpisodeNumberLabel(first, fallbackOrdinal: 1))"
            )
        }

        if let lastPlayedIdx = sorted.lastIndex(where: { $0.userData?.played == true }) {
            let nextUnplayed = sorted.dropFirst(lastPlayedIdx + 1).first(where: { $0.userData?.played != true })
                ?? sorted.first(where: { $0.userData?.played != true })
                ?? sorted[0]
            let ordinal = (sorted.firstIndex(of: nextUnplayed) ?? 0) + 1
            return SeriesPrimaryAction(
                episode: nextUnplayed,
                kind: .continue,
                label: "继续播放 \(formatEpisodeNumberLabel(nextUnplayed, fallbackOrdinal: ordinal))"
            )
        }

        let first = sorted[0]
        return SeriesPrimaryAction(
            episode: first,
            kind: .playFirst,
            label: "开始播放 \(formatEpisodeNumberLabel(first, fallbackOrdinal: 1))"
        )
    }

    static func formatEpisodeNumberLabel(_ episode: EmbyItem, fallbackOrdinal: Int) -> String {
        let num = episode.indexNumber ?? fallbackOrdinal
        if let season = episode.parentIndexNumber, season > 1 {
            return "第 \(season) 季 第 \(num) 集"
        }
        return "第 \(num) 集"
    }
}

enum CardLayoutPolicy {
    static let landscapeAspectThreshold: Double = 1.2

    static func shouldUseLandscape(_ items: [EmbyItem]) -> Bool {
        shouldUseLandscapeRatios(items.map(\.primaryImageAspectRatio))
    }

    static func shouldUseLandscapeRatios(_ ratios: [Double?]) -> Bool {
        let valid = ratios.compactMap { $0 }.filter { $0 > 0 && $0.isFinite }
        guard !valid.isEmpty else { return false }
        let landscapeCount = valid.filter { $0 >= landscapeAspectThreshold }.count
        return landscapeCount * 2 > valid.count
    }
}

enum CardImageResult: Equatable {
    case url(String, imageType: String)
    case placeholder(isFolder: Bool)
}

enum PosterImageResolver {
    static func normalizeMaxWidth(_ maxWidth: Int) -> Int {
        switch maxWidth {
        case ...180: return 180
        case ...480: return 360
        case ...960: return 720
        default: return 1440
        }
    }

    static func resolveCardImage(
        baseUrl: String,
        item: EmbyItem,
        maxWidth: Int = 360,
        quality: Int = 85,
        preferThumb: Bool = false
    ) -> CardImageResult {
        let cleanBase = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let bucketWidth = normalizeMaxWidth(maxWidth)
        let primaryTag = item.imageTags.first { $0.key.caseInsensitiveCompare("Primary") == .orderedSame }?.value
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let thumbTag = item.imageTags.first { $0.key.caseInsensitiveCompare("Thumb") == .orderedSame }?.value
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let validPrimary = (primaryTag?.isEmpty == false) ? primaryTag : nil
        let validThumb = (thumbTag?.isEmpty == false) ? thumbTag : nil

        if preferThumb {
            if let validThumb {
                return .url("\(cleanBase)/Items/\(item.id)/Images/Thumb?maxWidth=\(bucketWidth)&quality=\(quality)&tag=\(validThumb)", imageType: "Thumb")
            }
            if let validPrimary {
                return .url("\(cleanBase)/Items/\(item.id)/Images/Primary?maxWidth=\(bucketWidth)&quality=\(quality)&tag=\(validPrimary)", imageType: "Primary")
            }
        } else {
            if let validPrimary {
                return .url("\(cleanBase)/Items/\(item.id)/Images/Primary?maxWidth=\(bucketWidth)&quality=\(quality)&tag=\(validPrimary)", imageType: "Primary")
            }
            if let validThumb {
                return .url("\(cleanBase)/Items/\(item.id)/Images/Thumb?maxWidth=\(bucketWidth)&quality=\(quality)&tag=\(validThumb)", imageType: "Thumb")
            }
        }

        let lower = item.type.lowercased()
        let isFolderLike = item.isFolder || lower == "folder" || lower == "collectionfolder"
        return .placeholder(isFolder: isFolderLike)
    }
}
