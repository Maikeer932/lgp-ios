import Foundation
import Combine

/// 统计只随当前账号显示，不随线路变化。不把认证信息写入统计缓存。
final class ServerActivityStore: ObservableObject {
    static let shared = ServerActivityStore()
    private let defaults: UserDefaults
    private var refreshed = [String: Date]()
    private var loading = Set<String>()
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(_ server: ServerProfile) -> String {
        "activity.v1.\(server.id.utf8.count).\(server.id).\(server.userId)"
    }

    func subtitle(for server: ServerProfile) -> String {
        guard server.hasValidSession else { return "未登录" }
        let k = key(server)
        var time = "暂无观看记录"
        if let date = defaults.object(forKey: k + ".watched") as? Date {
            let f = DateFormatter()
            f.locale = Locale(identifier: "zh_CN")
            let calendar = Calendar.current
            if calendar.isDateInToday(date) { f.dateFormat = "今天 HH:mm" }
            else if calendar.isDateInYesterday(date) { f.dateFormat = "昨天 HH:mm" }
            else { f.dateFormat = calendar.isDate(date, equalTo: Date(), toGranularity: .year) ? "M月d日" : "yyyy年M月d日" }
            time = "上次观看 " + f.string(from: date)
        }
        let count = (defaults.object(forKey: k + ".count") as? NSNumber).map {
            NumberFormatter.localizedString(from: $0, number: .decimal) + " 部影片"
        } ?? "影片数待同步"
        return time + " · " + count
    }

    @MainActor func watched(_ server: ServerProfile, at date: Date = Date()) {
        let k = key(server) + ".watched"
        guard server.hasValidSession, date > (defaults.object(forKey: k) as? Date ?? .distantPast) else { return }
        objectWillChange.send()
        defaults.set(date, forKey: k)
    }

    @MainActor func record(_ counts: LibraryItemCounts, for server: ServerProfile) {
        let (n, overflow) = counts.movieCount.addingReportingOverflow(counts.seriesCount)
        guard !overflow, server.hasValidSession, counts.movieCount >= 0, counts.seriesCount >= 0 else { return }
        let k = key(server) + ".count"
        guard (defaults.object(forKey: k) as? NSNumber)?.intValue != n else { return }
        objectWillChange.send()
        defaults.set(n, forKey: k)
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
            if let c, let movies = c.MovieCount, let series = c.SeriesCount {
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
