import Foundation
import Combine
import SwiftUI

/// 统计只随当前账号显示，不随线路变化。不把认证信息写入统计缓存。
final class ServerActivityStore: ObservableObject {
    static let shared = ServerActivityStore()
    private static let decimalFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        return formatter
    }()

    private let defaults: UserDefaults
    private var refreshed = [String: Date]()
    private var loading = Set<String>()
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ server: ServerProfile) -> String {
        "activity.v1.\(server.id.utf8.count).\(server.id).\(server.userId)"
    }

    static func formatCount(_ value: Int) -> String {
        decimalFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    struct ActivityParts: Equatable {
        let time: String
        let counts: String
    }

    static func formatParts(
        watchedAt: Date?,
        movieCount: Int?,
        seriesCount: Int?,
        now: Date = Date()
    ) -> ActivityParts {
        let time: String
        if let date = watchedAt {
            let elapsed = max(0, Int(now.timeIntervalSince(date)))
            if elapsed < 60 {
                time = "刚刚"
            } else if elapsed < 3_600 {
                time = "\(elapsed / 60)分钟前"
            } else if elapsed < 86_400 {
                time = "\(elapsed / 3_600)小时前"
            } else {
                time = "\(elapsed / 86_400)天前"
            }
        } else {
            time = "暂无观看记录"
        }

        let count: String
        if let movieCount, let seriesCount, movieCount >= 0, seriesCount >= 0 {
            count = "电影 \(formatCount(movieCount)) 部 · 剧集 \(formatCount(seriesCount)) 部"
        } else {
            count = "影片数待同步"
        }
        return ActivityParts(time: time, counts: count)
    }

    static func format(
        watchedAt: Date?,
        movieCount: Int?,
        seriesCount: Int?,
        now: Date = Date()
    ) -> String {
        let p = formatParts(watchedAt: watchedAt, movieCount: movieCount, seriesCount: seriesCount, now: now)
        return "\(p.time) · \(p.counts)"
    }

    func parts(for server: ServerProfile, now: Date = Date()) -> ActivityParts? {
        guard server.hasValidSession else { return nil }
        let k = key(server)
        let watched = defaults.object(forKey: k + ".watched") as? Date
        let movies = (defaults.object(forKey: k + ".movies") as? NSNumber)?.intValue
        let series = (defaults.object(forKey: k + ".series") as? NSNumber)?.intValue
        return Self.formatParts(watchedAt: watched, movieCount: movies, seriesCount: series, now: now)
    }

    func subtitle(for server: ServerProfile, now: Date = Date()) -> String {
        guard let p = parts(for: server, now: now) else { return "未登录" }
        return "\(p.time) · \(p.counts)"
    }

    @MainActor func watched(_ server: ServerProfile, at date: Date = Date()) {
        let k = key(server) + ".watched"
        guard server.hasValidSession, date > (defaults.object(forKey: k) as? Date ?? .distantPast) else { return }
        objectWillChange.send()
        defaults.set(date, forKey: k)
    }

    @MainActor func record(_ counts: LibraryItemCounts, for server: ServerProfile) {
        guard server.hasValidSession, counts.movieCount >= 0, counts.seriesCount >= 0 else { return }
        let k = key(server)
        let oldMovies = (defaults.object(forKey: k + ".movies") as? NSNumber)?.intValue
        let oldSeries = (defaults.object(forKey: k + ".series") as? NSNumber)?.intValue
        guard oldMovies != counts.movieCount || oldSeries != counts.seriesCount else { return }
        objectWillChange.send()
        defaults.set(counts.movieCount, forKey: k + ".movies")
        defaults.set(counts.seriesCount, forKey: k + ".series")
    }

    @MainActor func refresh(_ servers: [ServerProfile], client: EmbyApiClient) async {
        for server in servers where server.hasValidSession {
            guard !Task.isCancelled else { return }
            let k = key(server)
            guard Date().timeIntervalSince(refreshed[k] ?? .distantPast) > 300,
                  loading.insert(k).inserted else { continue }
            defer { loading.remove(k) }
            async let counts = fetch(server, path: "/Items/Counts", query: ["UserId": server.userId], client: client)
            async let history = fetch(server, path: "/Users/\(server.userId)/Items", query: [
                "Recursive":"true", "SortBy":"DatePlayed", "SortOrder":"Descending",
                "IncludeItemTypes":"Movie,Episode,Video", "EnableImages":"false",
                "EnableUserData":"true", "Limit":"1"
            ], client: client)
            let (c, h) = await (counts, history)
            guard !Task.isCancelled else { return }
            if let c, let movies = c.MovieCount, let series = c.SeriesCount, movies >= 0, series >= 0 {
                record(LibraryItemCounts(movieCount: movies, seriesCount: series), for: server)
            }
            if let value = h?.Items?.first?.UserData?.LastPlayedDate {
                let f = ISO8601DateFormatter()
                f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = f.date(from: value) ?? ISO8601DateFormatter().date(from: value), date <= Date() {
                    watched(server, at: date)
                }
            }
            if c != nil && h != nil { refreshed[k] = Date() }
        }
    }

    private struct ResultData: Decodable, Sendable {
        struct Item: Decodable, Sendable {
            struct History: Decodable, Sendable { let LastPlayedDate: String? }
            let UserData: History?
        }
        let MovieCount: Int?
        let SeriesCount: Int?
        let Items: [Item]?
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private func fetch(_ server: ServerProfile, path: String, query: [String:String], client: EmbyApiClient) async -> ResultData? {
        guard var parts = URLComponents(string: server.activeUrl), let scheme = parts.scheme,
              ["http","https"].contains(scheme.lowercased()), parts.host != nil else { return nil }
        parts.path = (parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path) + path
        parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts.url else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        req.setValue(server.accessToken, forHTTPHeaderField: "X-Emby-Token")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await client.urlSession.data(for: req, delegate: NoRedirect()),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(ResultData.self, from: data)
    }
}

/// 限制在相关可见视图内的分钟级相对时间刷新（页面出现、回前台立即刷新，可见期间每分钟更新，不触发网络请求）。
private struct ServerActivityMinuteTicker: ViewModifier {
    let isActive: Bool
    @Binding var now: Date
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        let running = isActive && scenePhase == .active
        content
            .onAppear {
                if isActive { now = Date() }
            }
            .onChange(of: isActive) { active in
                if active { now = Date() }
            }
            .onChange(of: scenePhase) { phase in
                if isActive && phase == .active { now = Date() }
            }
            .task(id: running) {
                guard running else { return }
                now = Date()
                while !Task.isCancelled {
                    let current = Date()
                    let remainder = current.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                    let sleepSeconds = max(1, 60 - remainder)
                    try? await Task.sleep(nanoseconds: UInt64(sleepSeconds * 1_000_000_000))
                    guard !Task.isCancelled else { break }
                    now = Date()
                }
            }
    }
}

extension View {
    func serverActivityMinuteRefresh(isActive: Bool = true, now: Binding<Date>) -> some View {
        modifier(ServerActivityMinuteTicker(isActive: isActive, now: now))
    }
}
