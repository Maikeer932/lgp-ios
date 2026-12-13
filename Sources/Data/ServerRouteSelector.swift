import Foundation

struct RouteProbeResult: Equatable {
    let url: String
    let index: Int
    let latencyMs: Int64?
}

/// 多线路测速与自动切换（1:1 照抄安卓 ServerRouteSelector.kt）。
enum ServerRouteSelector {
    static let probeIntervalMs: Int64 = 30 * 60 * 1000

    static func shouldProbeRoutes(
        _ profile: ServerProfile,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> Bool {
        guard profile.urls.count > 1 else { return false }
        guard profile.lockedUrlIndex == nil else { return false }
        if profile.lastLatencyCheckMs <= 0 { return true }
        return (nowMs - profile.lastLatencyCheckMs) >= probeIntervalMs
    }

    static func probeAndSelectFastest(
        _ profile: ServerProfile,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        probeLatencyMs: @escaping @Sendable (String) async -> Int64?
    ) async -> ServerProfile {
        guard !profile.urls.isEmpty else { return profile }
        let results: [RouteProbeResult] = await withTaskGroup(of: RouteProbeResult.self) { group in
            for (idx, url) in profile.urls.enumerated() {
                group.addTask {
                    let ms = await probeLatencyMs(url)
                    return RouteProbeResult(url: url, index: idx, latencyMs: ms)
                }
            }
            var collected: [RouteProbeResult] = []
            for await item in group {
                collected.append(item)
            }
            return collected.sorted { $0.index < $1.index }
        }

        var latencyMap: [String: Int64] = [:]
        for r in results {
            if let ms = r.latencyMs, ms >= 0 {
                latencyMap[r.url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))] = ms
            }
        }
        let best = results
            .filter { ($0.latencyMs ?? -1) >= 0 }
            .min { ($0.latencyMs ?? .max) < ($1.latencyMs ?? .max) }

        var copy = profile
        if let locked = profile.lockedUrlIndex {
            copy.activeUrlIndex = min(max(locked, 0), profile.urls.count - 1)
        } else {
            copy.activeUrlIndex = best?.index ?? min(max(profile.activeUrlIndex, 0), profile.urls.count - 1)
        }
        copy.lastLatencyCheckMs = nowMs
        copy.lastMeasuredLatencyMs = latencyMap
        return copy
    }

    static func nextFailoverIndex(
        urlsCount: Int,
        failedIndex: Int,
        lockedIndex: Int? = nil
    ) -> Int? {
        guard urlsCount > 1, lockedIndex == nil else { return nil }
        return (failedIndex + 1) % urlsCount
    }
}
