import Foundation

struct ServerIconItem: Codable, Equatable, Identifiable {
    var id: String { url }
    let name: String
    let url: String
}

struct ServerIconPackSource: Codable, Equatable, Identifiable {
    var id: String { url }
    let url: String
    let name: String
    let icons: [ServerIconItem]
}

/// 服务器多链接批量图标库解析器（1:1 照抄安卓 ServerIconPackStore.kt）：
/// 兼容 Emby / QuantumultX / Forward / SenPlayer / Clash 等 JSON 及纯文本 URL 列表。
enum ServerIconPackParser {
    static let maxIconsPerPack = 400
    static let maxTotalIcons = 1200

    struct ParsedPack: Equatable {
        let packName: String
        let icons: [ServerIconItem]
    }

    static func parseWithTitle(rawBody: String, sourceUrl: String = "") -> ParsedPack {
        let trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return ParsedPack(packName: defaultPackName(sourceUrl), icons: [])
        }

        var detectedName: String? = nil
        var parsedFromJson: [ServerIconItem] = []

        if let data = trimmed.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            var listElement: [Any]? = nil
            if let arr = root as? [Any] {
                listElement = arr
            } else if let obj = root as? [String: Any] {
                for key in ["name", "title", "description"] {
                    if let s = obj[key] as? String {
                        let clean = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty {
                            detectedName = clean
                            break
                        }
                    }
                }
                for key in ["icons", "items", "data", "list"] {
                    if let arr = obj[key] as? [Any] {
                        listElement = arr
                        break
                    }
                }
            }

            if let listElement {
                for el in listElement {
                    if let rawStr = el as? String {
                        let u = rawStr.trimmingCharacters(in: .whitespacesAndNewlines)
                        if isValidHttpUrl(u) {
                            parsedFromJson.append(ServerIconItem(name: extractFileName(u), url: u))
                        }
                    } else if let dict = el as? [String: Any] {
                        var foundUrl: String? = nil
                        for k in ["url", "icon", "img", "image", "src", "link"] {
                            if let s = dict[k] as? String {
                                let u = s.trimmingCharacters(in: .whitespacesAndNewlines)
                                if isValidHttpUrl(u) {
                                    foundUrl = u
                                    break
                                }
                            }
                        }
                        guard let url = foundUrl else { continue }
                        var foundName: String? = nil
                        for k in ["name", "title", "label"] {
                            if let s = dict[k] as? String {
                                let n = s.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !n.isEmpty {
                                    foundName = n
                                    break
                                }
                            }
                        }
                        parsedFromJson.append(ServerIconItem(name: foundName ?? extractFileName(url), url: url))
                    }
                }
            }
        }

        if !parsedFromJson.isEmpty {
            return ParsedPack(
                packName: detectedName ?? defaultPackName(sourceUrl),
                icons: deduplicated(parsedFromJson, limit: maxIconsPerPack)
            )
        }

        // 纯文本每行一个 URL
        let trimChars = CharacterSet(charactersIn: "\"', \t\r\n")
        var lineItems: [ServerIconItem] = []
        trimmed.enumerateLines { line, _ in
            let cleaned = line.trimmingCharacters(in: trimChars)
            if isValidHttpUrl(cleaned) {
                lineItems.append(ServerIconItem(name: extractFileName(cleaned), url: cleaned))
            }
        }
        return ParsedPack(
            packName: detectedName ?? defaultPackName(sourceUrl),
            icons: deduplicated(lineItems, limit: maxIconsPerPack)
        )
    }

    static func parse(_ rawBody: String) -> [ServerIconItem] {
        parseWithTitle(rawBody: rawBody).icons
    }

    static func isValidHttpUrl(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://")
    }

    private static func deduplicated(_ items: [ServerIconItem], limit: Int) -> [ServerIconItem] {
        var seen = Set<String>()
        var result: [ServerIconItem] = []
        result.reserveCapacity(min(items.count, limit))
        for item in items {
            if seen.insert(item.url).inserted {
                result.append(item)
                if result.count >= limit { break }
            }
        }
        return result
    }

    private static func extractFileName(_ url: String) -> String {
        let withoutQuery = url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? url
        let lastSegment = withoutQuery.split(separator: "/").last.map(String.init) ?? withoutQuery
        let decoded = lastSegment.removingPercentEncoding ?? lastSegment
        let withoutExt: String
        if let dotIdx = decoded.lastIndex(of: ".") {
            withoutExt = String(decoded[..<dotIdx])
        } else {
            withoutExt = decoded
        }
        return String(withoutExt.prefix(28))
    }

    private static func defaultPackName(_ url: String) -> String {
        let clean = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return "图标库" }
        let file = extractFileName(clean)
        if !file.isEmpty { return String(file.prefix(20)) }
        if let host = URL(string: clean)?.host, !host.isEmpty {
            return host
        }
        return "图标库"
    }
}

enum ServerIconPackError: LocalizedError {
    case invalidUrl
    case httpError(Int)
    case emptyPack

    var errorDescription: String? {
        switch self {
        case .invalidUrl:
            return "请输入以 http:// 或 https:// 开头的图标库链接"
        case let .httpError(code):
            return "请求失败（HTTP \(code)）"
        case .emptyPack:
            return "未在链接中解析到有效图标"
        }
    }
}

/// 本地持久化图标库列表（仅用户点击"添加"时下载一次，不在冷启动发任何请求）。
final class ServerIconPackStore {
    static let shared = ServerIconPackStore()

    private let defaults: UserDefaults
    private let key = "lg_server_icon_pack_store_packs_v1"
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(userDefaults: UserDefaults = .standard) {
        self.defaults = userDefaults
    }

    func loadPacks() -> [ServerIconPackSource] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? decoder.decode([ServerIconPackSource].self, from: data) else {
            return []
        }
        return decoded
    }

    func savePacks(_ packs: [ServerIconPackSource]) {
        if let data = try? encoder.encode(packs) {
            defaults.set(data, forKey: key)
        }
    }

    func mergedIcons(_ packs: [ServerIconPackSource]) -> [ServerIconItem] {
        var seen = Set<String>()
        var merged: [ServerIconItem] = []
        for pack in packs {
            for icon in pack.icons {
                if seen.insert(icon.url).inserted {
                    merged.append(icon)
                    if merged.count >= ServerIconPackParser.maxTotalIcons {
                        return merged
                    }
                }
            }
        }
        return merged
    }

    func removePack(url: String) -> [ServerIconPackSource] {
        let updated = loadPacks().filter { $0.url != url }
        savePacks(updated)
        return updated
    }

    func addOrRefreshPack(rawUrl: String, session: URLSession = .shared) async throws -> (ServerIconPackSource, [ServerIconPackSource]) {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ServerIconPackParser.isValidHttpUrl(trimmed), let url = URL(string: trimmed) else {
            throw ServerIconPackError.invalidUrl
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ServerIconPackError.httpError(http.statusCode)
        }

        let body = String(data: data, encoding: .utf8) ?? ""
        let parsed = ServerIconPackParser.parseWithTitle(rawBody: body, sourceUrl: trimmed)
        guard !parsed.icons.isEmpty else {
            throw ServerIconPackError.emptyPack
        }

        let newPack = ServerIconPackSource(url: trimmed, name: parsed.packName, icons: parsed.icons)
        let existing = loadPacks().filter { $0.url != trimmed }
        let updated = existing + [newPack]
        savePacks(updated)
        return (newPack, updated)
    }
}
