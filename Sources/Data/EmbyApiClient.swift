import CryptoKit
import Foundation

struct ApiError: Error, LocalizedError, Equatable {
    let statusCode: Int
    let serverMessage: String

    var errorDescription: String? { serverMessage }
}

/// Emby / 流光画廊网络客户端（1:1 照抄安卓 EmbyApiClient.kt，基于 URLSession HTTP/2）。
final class EmbyApiClient: HomeDataSource, @unchecked Sendable {
    static let galleryHost = ServerProfile.galleryHost
    static let galleryBaseUrl = ServerProfile.galleryBaseUrl
    private static let retryBackoffNs: UInt64 = 300_000_000

    let sessionStore: SessionStore
    let requestCounter: RequestCounter
    let certTrustStore: ServerCertTrustStore
    let trustDelegate: LgURLSessionTrustDelegate
    let urlSession: URLSession

    private let coalescer = InFlightRequestCoalescer()
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()
    private let stateLock = NSLock()

    var onLine2FallbackToMain: (() -> Void)?
    private var lastLine2CheckMs: Int64 = 0
    private var cachedGalleryWives: [String] = []
    private var lastWivesCheckMs: Int64 = 0

    init(
        sessionStore: SessionStore,
        requestCounter: RequestCounter = RequestCounter(),
        certTrustStore: ServerCertTrustStore = ServerCertTrustStore(),
        urlSessionOverride: URLSession? = nil
    ) {
        self.sessionStore = sessionStore
        self.requestCounter = requestCounter
        self.certTrustStore = certTrustStore
        self.trustDelegate = LgURLSessionTrustDelegate(trustStore: certTrustStore)

        if let urlSessionOverride {
            self.urlSession = urlSessionOverride
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 25
            config.timeoutIntervalForResource = 60
            config.httpMaximumConnectionsPerHost = 6
            config.urlCache = URLCache(memoryCapacity: 20 * 1024 * 1024, diskCapacity: 100 * 1024 * 1024)
            self.urlSession = URLSession(configuration: config, delegate: trustDelegate, delegateQueue: nil)
        }
    }

    func activeBaseUrl() -> String {
        let url = sessionStore.activeServer?.activeUrl ?? ""
        return url.isEmpty ? Self.galleryBaseUrl : url
    }

    func activeServerId() -> String {
        sessionStore.activeServer?.id ?? ServerProfile.galleryServerId
    }

    // --- 认证与系统信息 ---

    func getPublicSystemInfo(baseUrl: String) async throws -> SystemPublicInfo {
        let cleanBase = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let url = "\(cleanBase)/System/Info/Public"
        return try await coalescer.execute(key: "public:\(url)") { [self] in
            var req = try makeRequest(urlString: url, method: "GET", tokenOverride: "")
            req.timeoutInterval = 10
            return try await executeJsonOnce(req, decodeAs: SystemPublicInfo.self)
        }
    }

    func probeRouteLatencyMs(baseUrl: String) async -> Int64? {
        let cleanBase = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let url = "\(cleanBase)/System/Info/Public"
        guard var req = try? makeRequest(urlString: url, method: "GET", tokenOverride: "") else { return nil }
        req.timeoutInterval = 8
        let t0 = DispatchTime.now().uptimeNanoseconds
        do {
            recordRequestIfNeeded(req)
            let (_, response) = try await urlSession.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            let elapsedMs = Int64((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
            return max(1, elapsedMs)
        } catch {
            return nil
        }
    }

    func authenticateByName(
        username: String,
        password: String,
        baseUrl: String = EmbyApiClient.galleryBaseUrl
    ) async throws -> AuthResponse {
        let cleanBase = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var req = try makeRequest(urlString: "\(cleanBase)/Users/AuthenticateByName", method: "POST", tokenOverride: "")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(AuthRequest(username: username, pw: password))
        do {
            return try await executeJsonOnce(req, decodeAs: AuthResponse.self)
        } catch let err as ApiError {
            if err.statusCode == 403 && !ServerProfile.isGalleryUrl(cleanBase) {
                let lower = err.serverMessage.lowercased()
                if lower.contains("client") || lower.contains("device") || lower.contains("forbidden") || lower.contains("不允许") {
                    throw ApiError(statusCode: 403, serverMessage: "该服务器不允许本客户端，请联系服主")
                }
            }
            throw err
        }
    }

    /// 退出登录并通知 Emby 注销当前设备会话（不阻塞 UI，失败静默忽略）。
    func logoutSession(baseUrl: String, token: String) async {
        let cleanBase = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanBase.isEmpty, !token.isEmpty else { return }
        guard var req = try? makeRequest(urlString: "\(cleanBase)/Sessions/Logout", method: "POST", tokenOverride: token) else {
            return
        }
        req.timeoutInterval = 8
        _ = try? await urlSession.data(for: req)
    }

    // --- 首页与媒体库 ---

    func getViews(userId: String) async throws -> [EmbyItem] {
        let resp: ItemsResponse = try await executeGetCoalesced { base in
            "\(base)/Users/\(userId)/Views"
        }
        return resp.items
    }

    func getResumeItems(userId: String, limit: Int = 20) async throws -> [EmbyItem] {
        let resp: ItemsResponse = try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Users/\(userId)/Items/Resume", query: [
                ("Limit", String(limit)),
                ("Fields", "PrimaryImageAspectRatio"),
                ("EnableImageTypes", "Primary,Thumb"),
                ("ImageTypeLimit", "1"),
            ])
        }
        return resp.items
    }

    func getLatestItems(userId: String, parentId: String, limit: Int = 16) async throws -> [EmbyItem] {
        try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Users/\(userId)/Items/Latest", query: [
                ("ParentId", parentId),
                ("Limit", String(limit)),
                ("Fields", "PrimaryImageAspectRatio"),
                ("EnableImageTypes", "Primary,Thumb"),
                ("ImageTypeLimit", "1"),
            ])
        }
    }

    func getTvShowsHomeItems(userId: String, parentId: String, limit: Int = 16) async throws -> [EmbyItem] {
        let resp: ItemsResponse = try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Users/\(userId)/Items", query: [
                ("ParentId", parentId),
                ("Recursive", "true"),
                ("IncludeItemTypes", "Series"),
                ("SortBy", "DateCreated"),
                ("SortOrder", "Descending"),
                ("Limit", String(limit)),
                ("Fields", "PrimaryImageAspectRatio"),
                ("EnableImageTypes", "Primary,Thumb"),
                ("ImageTypeLimit", "1"),
                ("EnableTotalRecordCount", "false"),
            ])
        }
        return resp.items
    }

    func getMixedHomeItems(userId: String, parentId: String, limit: Int = 16, isFallback: Bool = false) async throws -> [EmbyItem] {
        if isFallback {
            requestCounter.recordOtherCustomLabel("Items(兜底递归)", serverId: activeServerId())
        }
        let params = HomeRowQueryPolicy.buildMixedHomeQueryParams(parentId: parentId, limit: limit)
        let resp: ItemsResponse = try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Users/\(userId)/Items", query: params)
        }
        return resp.items
    }

    func getBoxSetsHomeItems(userId: String, parentId: String, limit: Int = 16) async throws -> [EmbyItem] {
        try await getCategoryItems(
            userId: userId,
            parentId: parentId,
            startIndex: 0,
            limit: limit,
            listMode: CategoryListMode.boxsets
        ).items
    }

    func getCategoryItems(
        userId: String,
        parentId: String,
        startIndex: Int,
        limit: Int = 50,
        listMode: String = CategoryListMode.movies,
        sortBy: String? = nil,
        sortOrder: String? = nil
    ) async throws -> ItemsResponse {
        let params = CategoryQueryBuilder.buildQueryParams(
            parentId: parentId,
            listMode: listMode,
            startIndex: startIndex,
            limit: limit,
            sortBy: sortBy,
            sortOrder: sortOrder
        )
        let sortedQuery = params.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        return try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Users/\(userId)/Items", query: sortedQuery)
        }
    }

    func getLibraryItemCounts(userId: String) async throws -> LibraryItemCounts {
        try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Items/Counts", query: [("UserId", userId)])
        }
    }

    func probeLibrarySnapshot(userId: String) async -> LibraryProbeSnapshot {
        async let countsTask = try? getLibraryItemCounts(userId: userId)
        async let latestTask: ItemsResponse? = try? executeGetCoalesced { base in
            Self.buildURL("\(base)/Users/\(userId)/Items", query: [
                ("Recursive", "true"),
                ("IncludeItemTypes", "Movie,Series"),
                ("SortBy", "DateCreated"),
                ("SortOrder", "Descending"),
                ("Limit", "1"),
                ("EnableTotalRecordCount", "false"),
            ])
        }
        let counts = (await countsTask) ?? LibraryItemCounts()
        let latestId = (await latestTask)?.items.first?.id ?? ""
        return LibraryProbeSnapshot(
            movieCount: counts.movieCount,
            seriesCount: counts.seriesCount,
            episodeCount: counts.episodeCount,
            latestItemId: latestId
        )
    }

    func getShowcaseItems(userId: String, parentId: String, personName: String? = nil, limit: Int = 12) async throws -> [EmbyItem] {
        var query: [(String, String)] = [
            ("ParentId", parentId),
            ("Recursive", "true"),
            ("IncludeItemTypes", "Movie,Series"),
            ("SortBy", "Random"),
            ("Limit", String(limit)),
            ("Fields", "PrimaryImageAspectRatio,ProductionYear,CommunityRating,PremiereDate"),
        ]
        if let personName, !personName.isEmpty {
            query.append(("Persons", personName))
        }
        let finalQuery = query
        let resp: ItemsResponse = try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Users/\(userId)/Items", query: finalQuery)
        }
        return resp.items
    }

    // --- 详情 / 番剧 / 人物 / 收藏 / 搜索 ---

    func getItemDetail(userId: String, itemId: String) async throws -> EmbyItem {
        try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Users/\(userId)/Items/\(itemId)", query: [
                ("Fields", "OriginalTitle,Overview,Genres,Studios,People,Tags,CommunityRating,CriticRating,OfficialRating,PremiereDate,ProductionYear,RunTimeTicks,MediaSources,MediaStreams,Taglines,ProviderIds,Chapters"),
            ])
        }
    }

    func getSeriesEpisodes(userId: String, seriesId: String) async throws -> [EmbyItem] {
        let resp: ItemsResponse = try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Shows/\(seriesId)/Episodes", query: [
                ("UserId", userId),
                ("Fields", "Overview"),
                ("EnableImageTypes", "Primary,Thumb"),
                ("ImageTypeLimit", "1"),
            ])
        }
        return resp.items
    }

    func getSimilarItems(userId: String, itemId: String, limit: Int = 12) async throws -> [EmbyItem] {
        let resp: ItemsResponse = try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Items/\(itemId)/Similar", query: [
                ("UserId", userId),
                ("Limit", String(limit)),
                ("Fields", "PrimaryImageAspectRatio,ProductionYear,CommunityRating"),
                ("EnableImageTypes", "Primary,Thumb"),
                ("ImageTypeLimit", "1"),
            ])
        }
        return resp.items
    }

    func getItemsByIds(userId: String, ids: [String]) async throws -> [EmbyItem] {
        let cleanIds = Array(Set(ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }))
        guard !cleanIds.isEmpty else { return [] }
        let resp: ItemsResponse = try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Users/\(userId)/Items", query: [
                ("Ids", cleanIds.joined(separator: ",")),
                ("Fields", "PrimaryImageAspectRatio"),
                ("EnableImageTypes", "Primary,Thumb"),
                ("ImageTypeLimit", "1"),
            ])
        }
        return resp.items
    }

    func getWatchRooms() async throws -> [LobbyRoomItem] {
        guard let active = sessionStore.activeServer, active.isGallery else {
            return []
        }
        let token = sessionStore.getGalleryServer()?.accessToken.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !token.isEmpty else {
            throw ApiError(statusCode: 401, serverMessage: "未登录或令牌无效")
        }
        var req = try makeRequest(urlString: "\(ServerProfile.galleryBaseUrl)/lgroom/rooms", method: "GET", tokenOverride: token)
        req.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        req.setValue(sessionStore.appBuildCode, forHTTPHeaderField: "X-LG-App-Version")
        let (data, response) = try await urlSession.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw ApiError(statusCode: 0, serverMessage: "网络异常")
        }
        if !(200...299).contains(http.statusCode) {
            let bodyStr = String(data: data, encoding: .utf8)
            let msg = WatchRoomProtocol.parseHttpErrorMessage(bodyStr, fallback: http.statusCode == 401 ? "登录状态已失效" : "暂时无法使用一起看")
            throw ApiError(statusCode: http.statusCode, serverMessage: msg)
        }
        let decoded = try decoder.decode(LobbyRoomsResponse.self, from: data)
        return decoded.rooms
    }

    func getItemsByPerson(userId: String, personId: String, limit: Int = 500) async throws -> [EmbyItem] {
        let resp: ItemsResponse = try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Users/\(userId)/Items", query: [
                ("PersonIds", personId),
                ("Recursive", "true"),
                ("IncludeItemTypes", "Movie,Series"),
                ("SortBy", "DateCreated"),
                ("SortOrder", "Descending"),
                ("Limit", String(limit)),
                ("Fields", "PrimaryImageAspectRatio,ProductionYear,CommunityRating"),
                ("EnableImageTypes", "Primary,Thumb"),
                ("ImageTypeLimit", "1"),
            ])
        }
        return resp.items
    }

    func getFavoriteItems(userId: String, limit: Int = 100) async throws -> [EmbyItem] {
        let resp: ItemsResponse = try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Users/\(userId)/Items", query: [
                ("Filters", "IsFavorite"),
                ("Recursive", "true"),
                ("IncludeItemTypes", "Movie,Series,Episode,BoxSet"),
                ("Limit", String(limit)),
                ("SortBy", "DateCreated"),
                ("SortOrder", "Descending"),
                ("Fields", "PrimaryImageAspectRatio,ProductionYear,UserData"),
                ("EnableImageTypes", "Primary,Thumb"),
                ("ImageTypeLimit", "1"),
            ])
        }
        return resp.items
    }

    func getFavoritePersons(userId: String, limit: Int = 100) async throws -> [EmbyItem] {
        let resp: ItemsResponse = try await executeGetCoalesced { base in
            Self.buildURL("\(base)/Persons", query: [
                ("UserId", userId),
                ("Filters", "IsFavorite"),
                ("Limit", String(limit)),
                ("Fields", "PrimaryImageAspectRatio,UserData"),
                ("EnableImageTypes", "Primary"),
                ("ImageTypeLimit", "1"),
            ])
        }
        return resp.items
    }

    func setFavorite(userId: String, itemId: String, favorite: Bool) async throws {
        let req = try makeRequest(
            urlString: "\(activeBaseUrl())/Users/\(userId)/FavoriteItems/\(itemId)",
            method: favorite ? "POST" : "DELETE"
        )
        _ = try await executeRawOnce(req)
    }

    func setPlayed(userId: String, itemId: String, played: Bool) async throws {
        let req = try makeRequest(
            urlString: "\(activeBaseUrl())/Users/\(userId)/PlayedItems/\(itemId)",
            method: played ? "POST" : "DELETE"
        )
        _ = try await executeRawOnce(req)
    }

    func removeFromResume(userId: String, itemId: String) async throws {
        try await setPlayed(userId: userId, itemId: itemId, played: true)
        try await setPlayed(userId: userId, itemId: itemId, played: false)
    }

    func searchHints(term: String, limit: Int = 40) async throws -> [SearchHint] {
        let cleanTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTerm.isEmpty else { return [] }
        if let active = sessionStore.activeServer, active.hasValidSession {
            let activeUserId = active.userId
            let itemsResp: ItemsResponse? = try? await executeGetCoalesced { base in
                Self.buildURL("\(base)/Users/\(activeUserId)/Items", query: [
                    ("SearchTerm", cleanTerm),
                    ("Recursive", "true"),
                    ("IncludeItemTypes", "Movie,Series,BoxSet"),
                    ("Limit", String(limit)),
                    ("Fields", "PrimaryImageAspectRatio,ProductionYear"),
                    ("EnableImageTypes", "Primary,Thumb"),
                    ("ImageTypeLimit", "1"),
                ])
            }
            if let items = itemsResp?.items, !items.isEmpty {
                return items.map { item in
                    SearchHint(
                        itemId: item.id,
                        id: item.id,
                        name: item.name,
                        type: item.type,
                        isFolder: item.isFolder,
                        seriesId: item.seriesId,
                        series: item.seriesName,
                        runTimeTicks: item.runTimeTicks,
                        productionYear: item.productionYear,
                        primaryImageTag: item.imageTags["Primary"]
                    )
                }
            }
        }
        let uid = sessionStore.activeServer?.userId ?? ""
        let resp: SearchHintsResponse = try await executeGetCoalesced { base in
            var query: [(String, String)] = [("SearchTerm", cleanTerm), ("Limit", String(limit))]
            if !uid.isEmpty {
                query.append(("UserId", uid))
            }
            return Self.buildURL("\(base)/Search/Hints", query: query)
        }
        return resp.searchHints
    }

    // --- 播放接口（PlaybackInfo / Playing / Progress / Stopped / ActiveEncodings / 外挂字幕） ---

    private func deviceIdHash8() -> String {
        let digest = SHA256.hash(data: Data(sessionStore.deviceId.utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    func getPlaybackInfo(
        userId: String,
        itemId: String,
        reason: PlaybackInfoReason = .startPlayback,
        startTimeTicks: Int64 = 0
    ) async throws -> PlaybackInfoResponse {
        requestCounter.recordPlaybackInfoReason(reason, serverId: activeServerId())
        let isPlayback = (reason != .prefetch)
        E2ETraceBuffer.recordPlayerDiag("[E2E] SESSION op=info isPlayback=\(isPlayback ? 1 : 0) devHash=\(deviceIdHash8())")
        let body = PlaybackInfoRequestBody(
            userId: userId,
            maxStreamingBitrate: EmbyDeviceProfile.defaultOriginalBitrate,
            autoOpenLiveStream: isPlayback,
            isPlayback: isPlayback,
            deviceProfile: EmbyDeviceProfile.forMpv()
        )
        var query: [(String, String)] = [
            ("UserId", userId),
            ("IsPlayback", isPlayback ? "true" : "false"),
        ]
        if startTimeTicks > 0 {
            query.append(("StartTimeTicks", String(startTimeTicks)))
        }
        let urlStr = Self.buildURL("\(activeBaseUrl())/Items/\(itemId)/PlaybackInfo", query: query)
        var req = try makeRequest(urlString: urlStr, method: "POST")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        if reason == .prefetch {
            req.setValue("1", forHTTPHeaderField: "X-LG-Prewarm")
        }
        req.httpBody = try encoder.encode(body)
        return try await executeJsonOnce(req, decodeAs: PlaybackInfoResponse.self)
    }

    func reportPlaybackStart(_ report: PlaybackReportRequest) async throws {
        E2ETraceBuffer.recordPlayerDiag("[E2E] SESSION op=playing isPlayback=1 devHash=\(deviceIdHash8())")
        var req = try makeRequest(urlString: "\(activeBaseUrl())/Sessions/Playing", method: "POST")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(report)
        _ = try await executeRawOnce(req)
    }

    func reportPlaybackProgress(_ report: PlaybackReportRequest) async throws {
        var req = try makeRequest(urlString: "\(activeBaseUrl())/Sessions/Playing/Progress", method: "POST")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(report)
        _ = try await executeRawOnce(req)
    }

    func reportPlaybackStopped(_ report: PlaybackReportRequest) async throws {
        E2ETraceBuffer.recordPlayerDiag("[E2E] SESSION op=stopped isPlayback=0 devHash=\(deviceIdHash8())")
        var req = try makeRequest(urlString: "\(activeBaseUrl())/Sessions/Playing/Stopped", method: "POST")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try encoder.encode(report)
        _ = try await executeRawOnce(req)
    }

    func stopActiveEncodings(playSessionId: String) async {
        guard !playSessionId.isEmpty else { return }
        let urlStr = Self.buildURL("\(activeBaseUrl())/Videos/ActiveEncodings", query: [
            ("DeviceId", sessionStore.deviceId),
            ("PlaySessionId", playSessionId),
        ])
        guard let req = try? makeRequest(urlString: urlStr, method: "DELETE") else { return }
        _ = try? await executeRawOnce(req)
    }

    func downloadExternalSubtitle(urlString: String, localFileName: String) async -> URL? {
        guard let req = try? makeRequest(urlString: urlString, method: "GET") else { return nil }
        do {
            let (data, response) = try await urlSession.data(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
                .appendingPathComponent("lg_subtitles", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safeName = localFileName.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
            let fileURL = dir.appendingPathComponent(safeName)
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }

    // --- 画廊专属 /lgroom/me（缓存 1 天，绝不发给其他服务器） ---

    func refreshGalleryLine2Entitlement(force: Bool = false) async -> Bool? {
        guard let gallery = sessionStore.getGalleryServer() else { return nil }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        stateLock.lock()
        let cachedValid = !force && lastLine2CheckMs > 0 && (now - lastLine2CheckMs) < GalleryRoutePolicy.meCacheTtlMs
        stateLock.unlock()
        if cachedValid {
            return gallery.urls.contains { ServerProfile.isGalleryLine2Url($0) }
        }

        guard var req = try? makeRequest(urlString: "\(ServerProfile.galleryBaseUrl)/lgroom/me", method: "GET", tokenOverride: gallery.accessToken) else {
            return nil
        }
        req.setValue(gallery.accessToken, forHTTPHeaderField: "X-Emby-Token")
        req.setValue(sessionStore.appBuildCode, forHTTPHeaderField: "X-LG-App-Version")

        guard let data = try? await executeRawOnce(req),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        let hasLine2 = (obj["line2"] as? Bool) ?? false
        let wives = (obj["wives"] as? [String])?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } ?? []

        stateLock.lock()
        lastLine2CheckMs = now
        cachedGalleryWives = wives
        lastWivesCheckMs = now
        stateLock.unlock()

        sessionStore.updateServer(id: gallery.id) { cur in
            GalleryRoutePolicy.applyLine2Entitlement(cur, hasLine2: hasLine2)
        }
        return hasLine2
    }

    func getGalleryWives(force: Bool = false) async -> [String] {
        guard let active = sessionStore.activeServer, active.isGallery, active.hasValidSession else {
            return []
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        stateLock.lock()
        let valid = !force && lastWivesCheckMs > 0 && (now - lastWivesCheckMs) < 5 * 60_000
        let cached = cachedGalleryWives
        stateLock.unlock()
        if valid { return cached }
        _ = await refreshGalleryLine2Entitlement(force: true)
        stateLock.lock()
        defer { stateLock.unlock() }
        return cachedGalleryWives
    }

    // --- 图片 URL 构造（maxWidth 规范化到 180/360/720/1440，无 tag 不发请求） ---

    func imageURL(itemId: String, maxWidth: Int = 360, quality: Int = 85, imageType: String = "Primary", tag: String? = nil) -> URL? {
        guard let tag, !tag.isEmpty else { return nil }
        let bucket = PosterImageResolver.normalizeMaxWidth(maxWidth)
        return URL(string: "\(activeBaseUrl())/Items/\(itemId)/Images/\(imageType)?maxWidth=\(bucket)&quality=\(quality)&tag=\(tag)")
    }

    func primaryImageURL(for item: EmbyItem, maxWidth: Int = 360, preferThumb: Bool = false) -> URL? {
        let base = activeBaseUrl().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if case let .url(str, _) = PosterImageResolver.resolveCardImage(
            baseUrl: base,
            item: item,
            maxWidth: maxWidth,
            preferThumb: preferThumb
        ) {
            return URL(string: str)
        }
        if preferThumb, let backdropTag = item.backdropImageTags.first, !backdropTag.isEmpty {
            return backdropImageURL(itemId: item.id, index: 0, tag: backdropTag, maxWidth: maxWidth)
        }
        return nil
    }

    /// M2-B / S2 首页轮播与详情页统一高清竖版 Primary 图（1:1 对齐安卓 primaryHdImageUrl：Primary + maxWidth=1080 + quality=90）。
    func primaryHdImageURL(itemId: String, tag: String?) -> URL? {
        guard let tag, !tag.isEmpty else { return nil }
        let base = activeBaseUrl().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(base)/Items/\(itemId)/Images/Primary?maxWidth=1080&quality=90&tag=\(tag)")
    }

    func primaryHdImageURL(for item: EmbyItem) -> URL? {
        primaryHdImageURL(itemId: item.id, tag: item.imageTags["Primary"])
    }

    func backdropImageURL(itemId: String, index: Int = 0, tag: String, maxWidth: Int = 1440, quality: Int = 85) -> URL? {
        guard !tag.isEmpty else { return nil }
        let bucket = PosterImageResolver.normalizeMaxWidth(maxWidth)
        return URL(string: "\(activeBaseUrl())/Items/\(itemId)/Images/Backdrop/\(index)?maxWidth=\(bucket)&quality=\(quality)&tag=\(tag)")
    }

    // --- 核心执行器（并发合并 + 1 次重试 + 4xx 不重试 + 多线路 Failover） ---

    private func executeGetCoalesced<T: Decodable & Sendable>(urlBuilder: @escaping @Sendable (String) -> String) async throws -> T {
        let serverId = activeServerId()
        let initialBase = activeBaseUrl()
        let initialUrl = urlBuilder(initialBase)
        return try await coalescer.execute(key: "\(serverId)::\(initialUrl)") { [self] in
            do {
                let req = try makeRequest(urlString: initialUrl, method: "GET")
                return try await executeJsonOnce(req, decodeAs: T.self)
            } catch let err as ApiError {
                if (400...499).contains(err.statusCode) { throw err }
                try await Task.sleep(nanoseconds: Self.retryBackoffNs)
                let req = try makeRequest(urlString: initialUrl, method: "GET")
                return try await executeJsonOnce(req, decodeAs: T.self)
            } catch {
                if error is UntrustedServerCertError { throw error }
                let active = sessionStore.activeServer
                let nextIdx = active.flatMap {
                    ServerRouteSelector.nextFailoverIndex(urlsCount: $0.urls.count, failedIndex: $0.activeUrlIndex, lockedIndex: $0.lockedUrlIndex)
                }
                try await Task.sleep(nanoseconds: Self.retryBackoffNs)
                if let active, let nextIdx {
                    let fallbackBase = active.urls[nextIdx].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    let fallbackUrl = urlBuilder(fallbackBase)
                    let req = try makeRequest(urlString: fallbackUrl, method: "GET")
                    let result = try await executeJsonOnce(req, decodeAs: T.self)
                    sessionStore.updateServer(id: active.id) { cur in
                        var copy = cur
                        copy.activeUrlIndex = nextIdx
                        return copy
                    }
                    return result
                } else {
                    let req = try makeRequest(urlString: initialUrl, method: "GET")
                    return try await executeJsonOnce(req, decodeAs: T.self)
                }
            }
        }
    }

    private func executeJsonOnce<T: Decodable>(_ req: URLRequest, decodeAs type: T.Type) async throws -> T {
        let data = try await executeRawOnce(req)
        return try decoder.decode(T.self, from: data)
    }

    private func executeRawOnce(_ req: URLRequest) async throws -> Data {
        recordRequestIfNeeded(req)
        do {
            let (data, response) = try await urlSession.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                throw ApiError(statusCode: 0, serverMessage: "无效的服务器响应")
            }
            if !(200...299).contains(http.statusCode) {
                let bodyStr = String(data: data, encoding: .utf8) ?? ""
                if let urlStr = req.url?.absoluteString,
                   ServerProfile.isGalleryLine2Url(urlStr),
                   GalleryRoutePolicy.isLine2NotWhitelistedError(statusCode: http.statusCode, responseBody: bodyStr) {
                    if let gallery = sessionStore.servers.first(where: { $0.isGallery }) {
                        sessionStore.updateServer(id: gallery.id) { GalleryRoutePolicy.fallbackToMainLine($0) }
                    }
                    stateLock.lock()
                    lastLine2CheckMs = 0
                    stateLock.unlock()
                    onLine2FallbackToMain?()
                }
                throw ApiError(statusCode: http.statusCode, serverMessage: parseErrorMessage(code: http.statusCode, body: bodyStr))
            }
            return data
        } catch {
            if let urlStr = req.url?.absoluteString {
                let key = ServerProfile.extractHostPortKey(urlStr)
                if let certErr = trustDelegate.consumeUntrustedCertError(for: key) {
                    throw certErr
                }
            }
            throw error
        }
    }

    private func makeRequest(urlString: String, method: String, tokenOverride: String? = nil) throws -> URLRequest {
        guard let url = URL(string: urlString) else {
            throw ApiError(statusCode: 0, serverMessage: "无效地址")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method

        let host = url.host?.lowercased() ?? ""
        let isGalleryHost = ServerProfile.isGalleryUrl(host)
        let active = sessionStore.activeServer
        let matchesActiveHost = active?.urls.contains { ServerProfile.extractHost($0) == host } ?? false

        if matchesActiveHost || isGalleryHost || tokenOverride != nil {
            let token: String?
            if let tokenOverride {
                token = tokenOverride
            } else if matchesActiveHost {
                token = active?.accessToken
            } else if isGalleryHost {
                token = sessionStore.getGallerySession()?.accessToken
            } else {
                token = nil
            }
            req.setValue(sessionStore.currentAuthHeader(tokenOverride: token), forHTTPHeaderField: "X-Emby-Authorization")
        }

        // /lgroom/* 专属头绝不发给非画廊主机
        if isGalleryHost && url.path.hasPrefix("/lgroom/") {
            if let tok = sessionStore.getGallerySession()?.accessToken, !tok.isEmpty {
                req.setValue(tok, forHTTPHeaderField: "X-Emby-Token")
            }
            req.setValue(sessionStore.appBuildCode, forHTTPHeaderField: "X-LG-App-Version")
        }

        if !RequestCounter.isImageUrl(urlString) {
            req.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        return req
    }

    private func recordRequestIfNeeded(_ req: URLRequest) {
        guard let url = req.url else { return }
        let host = url.host?.lowercased() ?? ""
        if host == "127.0.0.1" || host == "localhost" { return }
        let active = sessionStore.activeServer
        let matchesActive = active?.urls.contains { ServerProfile.extractHost($0) == host } ?? false
        let metricServerId: String
        if matchesActive, let id = active?.id {
            metricServerId = id
        } else if ServerProfile.isGalleryUrl(host) {
            metricServerId = ServerProfile.galleryServerId
        } else {
            metricServerId = active?.id ?? RequestCounter.defaultServerId
        }
        requestCounter.recordUrl(url.absoluteString, method: req.httpMethod ?? "GET", serverId: metricServerId)
    }

    private func parseErrorMessage(code: Int, body: String) -> String {
        if !body.isEmpty, let data = body.data(using: .utf8),
           let parsed = try? decoder.decode(ErrorDetailResponse.self, from: data) {
            if let msg = parsed.detail ?? parsed.message ?? parsed.lowerMessage, !msg.isEmpty {
                return msg
            }
        }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed.count <= 160 && !trimmed.hasPrefix("<") {
            return trimmed
        }
        return "请求失败 (HTTP \(code))"
    }

    private static func buildURL(_ base: String, query: [(String, String)]) -> String {
        guard var comps = URLComponents(string: base) else { return base }
        comps.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return comps.url?.absoluteString ?? base
    }
}
