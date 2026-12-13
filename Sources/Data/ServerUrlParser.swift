import Foundation

struct ParsedServerInput: Equatable {
    var address: String = ""
    var port: String = ""
    var extraUrls: [String] = []
    var username: String = ""
    var password: String = ""
    var remark: String = ""

    var hasAnyField: Bool {
        !address.isEmpty || !username.isEmpty || !password.isEmpty || !extraUrls.isEmpty
    }
}

/// 剪贴板粘贴识别 + 协议/端口候选地址生成（1:1 照抄安卓 ServerUrlParser.kt）。
enum ServerUrlParser {
    private static let urlRegex = try! NSRegularExpression(
        pattern: #"https?://[^\s,，;；"'<>()（）\[\]【】]+"#,
        options: [.caseInsensitive]
    )
    private static let hostPortRegex = try! NSRegularExpression(
        pattern: #"^([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+|\d{1,3}(?:\.\d{1,3}){3})(?::(\d{1,5}))?(/[^\s]*)?$"#
    )
    private static let digitsRegex = try! NSRegularExpression(pattern: #"\d{1,5}"#)
    private static let leadingBulletsRegex = try! NSRegularExpression(pattern: #"^[\s•·\-*▪▸👉🔗🌐🔑👤🔒]+"#)
    private static let keyStripRegex = try! NSRegularExpression(pattern: #"[\d\s_-]+"#)

    private static let addressKeys = [
        "服务器地址", "主线路", "备用线路", "线路", "地址", "服务器", "域名",
        "server url", "server", "host", "url", "domain", "line",
    ]
    private static let portKeys = ["端口", "port"]
    private static let userKeys = ["用户名", "账号", "帐号", "用户", "username", "user", "account"]
    private static let passKeys = ["密码", "password", "passwd", "pass", "pwd"]
    private static let remarkKeys = ["备注", "服务器名", "名称", "服名", "name", "remark"]

    static func parseClipboardText(_ raw: String) -> ParsedServerInput {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return ParsedServerInput() }

        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if lines.count == 1 && !looksLikeKeyValueLine(lines[0]) {
            let single = cleanToken(lines[0])
            if let (addr, port) = splitAddressAndPort(single) {
                return ParsedServerInput(address: addr, port: port)
            }
        }

        var collectedUrls: [String] = []
        func appendUniqueUrl(_ u: String) {
            if !u.isEmpty && !collectedUrls.contains(u) {
                collectedUrls.append(u)
            }
        }

        var explicitPort = ""
        var username = ""
        var password = ""
        var remark = ""

        for rawLine in lines {
            let line = stripLeadingBullets(rawLine)
            if let (keyRaw, valRaw) = splitKeyValue(line) {
                let keyClean = keyRaw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                let keyNoDigits = replaceRegex(keyStripRegex, in: keyRaw.lowercased(), with: "")
                let value = valRaw.trimmingCharacters(in: .whitespacesAndNewlines)
                if value.isEmpty { continue }

                if matchesAnyKey(keyClean, keyNoDigits, portKeys) {
                    if explicitPort.isEmpty, let digits = firstMatch(digitsRegex, in: value) {
                        explicitPort = digits
                    }
                } else if matchesAnyKey(keyClean, keyNoDigits, userKeys) {
                    if username.isEmpty {
                        username = value.components(separatedBy: " ").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    }
                } else if matchesAnyKey(keyClean, keyNoDigits, passKeys) {
                    if password.isEmpty {
                        password = value.components(separatedBy: " ").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    }
                } else if matchesAnyKey(keyClean, keyNoDigits, remarkKeys) {
                    if remark.isEmpty { remark = value }
                } else if matchesAnyKey(keyClean, keyNoDigits, addressKeys) {
                    for u in extractUrlsOrHosts(value) { appendUniqueUrl(u) }
                } else {
                    for u in allMatches(urlRegex, in: value) { appendUniqueUrl(cleanToken(u)) }
                }
            } else {
                let found = allMatches(urlRegex, in: line).map { cleanToken($0) }
                if !found.isEmpty {
                    for u in found { appendUniqueUrl(u) }
                } else {
                    let token = cleanToken(line)
                    if fullMatch(hostPortRegex, in: token) {
                        appendUniqueUrl(token)
                    }
                }
            }
        }

        if collectedUrls.isEmpty && username.isEmpty && password.isEmpty {
            return ParsedServerInput()
        }

        let firstSplit = collectedUrls.first.flatMap { splitAddressAndPort($0) }
        let primaryAddress = firstSplit?.0 ?? ""
        let primaryPort: String
        if let p = firstSplit?.1, !p.isEmpty {
            primaryPort = p
        } else if !explicitPort.isEmpty {
            primaryPort = explicitPort
        } else {
            primaryPort = ""
        }

        let extras = collectedUrls.dropFirst().map { applyExplicitPortIfMissing($0, explicitPort: explicitPort) }
        return ParsedServerInput(
            address: primaryAddress,
            port: primaryPort,
            extraUrls: extras,
            username: username,
            password: password,
            remark: remark
        )
    }

    static func buildCandidateUrls(rawAddress: String, rawPort: String = "") -> [String] {
        let addr = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !addr.isEmpty else { return [] }
        let portOverride: Int? = {
            if let p = Int(rawPort.trimmingCharacters(in: .whitespacesAndNewlines)), (1...65535).contains(p) {
                return p
            }
            return nil
        }()

        let lower = addr.lowercased()
        let hasExplicitScheme = lower.hasPrefix("https://") || lower.hasPrefix("http://")
        if hasExplicitScheme {
            if let normalized = normalizeWithOptionalPort(addr, portOverride: portOverride) {
                return [normalized]
            }
            return []
        }

        guard let comps = URLComponents(string: "https://\(addr)"),
              let host = comps.host, !host.isEmpty else {
            return []
        }
        let path = normalizeSubpath(comps.percentEncodedPath)
        let embeddedPort = comps.port.flatMap { (1...65535).contains($0) ? $0 : nil }
        let finalPort = embeddedPort ?? portOverride

        guard let finalPort else {
            return ["https://\(host)\(path)"]
        }
        let httpsUrl = finalPort == 443 ? "https://\(host)\(path)" : "https://\(host):\(finalPort)\(path)"
        let httpUrl = finalPort == 80 ? "http://\(host)\(path)" : "http://\(host):\(finalPort)\(path)"
        return [httpsUrl, httpUrl]
    }

    static func isCleartextHttp(_ url: String) -> Bool {
        url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://")
    }

    private static func normalizeWithOptionalPort(_ urlWithScheme: String, portOverride: Int?) -> String? {
        guard let comps = URLComponents(string: urlWithScheme),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = comps.host, !host.isEmpty else {
            return nil
        }
        let path = normalizeSubpath(comps.percentEncodedPath)
        let port: Int
        if let p = comps.port, (1...65535).contains(p) {
            port = p
        } else if let portOverride {
            port = portOverride
        } else {
            port = -1
        }
        let omitPort = (scheme == "https" && (port == -1 || port == 443)) ||
            (scheme == "http" && (port == -1 || port == 80))
        return omitPort ? "\(scheme)://\(host)\(path)" : "\(scheme)://\(host):\(port)\(path)"
    }

    private static func normalizeSubpath(_ rawPath: String) -> String {
        let p = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !p.isEmpty else { return "" }
        return "/\(p)"
    }

    private static func splitAddressAndPort(_ raw: String) -> (String, String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let hasScheme = lower.hasPrefix("http://") || lower.hasPrefix("https://")
        guard let comps = URLComponents(string: hasScheme ? trimmed : "https://\(trimmed)"),
              let host = comps.host, !host.isEmpty else {
            return nil
        }
        let path = normalizeSubpath(comps.percentEncodedPath)
        let portStr = comps.port.flatMap { (1...65535).contains($0) ? String($0) : nil } ?? ""
        let addrWithoutPort = hasScheme ? "\(comps.scheme!.lowercased())://\(host)\(path)" : "\(host)\(path)"
        return (addrWithoutPort, portStr)
    }

    private static func applyExplicitPortIfMissing(_ rawUrl: String, explicitPort: String) -> String {
        guard !explicitPort.isEmpty,
              let portInt = Int(explicitPort), (1...65535).contains(portInt) else {
            return rawUrl
        }
        return buildCandidateUrls(rawAddress: rawUrl, rawPort: String(portInt)).first ?? rawUrl
    }

    private static func extractUrlsOrHosts(_ value: String) -> [String] {
        let explicit = allMatches(urlRegex, in: value).map { cleanToken($0) }
        if !explicit.isEmpty { return explicit }
        let firstToken = cleanToken(value.split(whereSeparator: { $0 == " " || $0 == "，" || $0 == "," }).first.map(String.init) ?? "")
        if fullMatch(hostPortRegex, in: firstToken) { return [firstToken] }
        return []
    }

    private static func cleanToken(_ s: String) -> String {
        let trimSet = CharacterSet(charactersIn: "/.,，;；)）]】")
        return s.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: trimSet)
    }

    private static func stripLeadingBullets(_ line: String) -> String {
        replaceRegex(leadingBulletsRegex, in: line, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func looksLikeKeyValueLine(_ line: String) -> Bool {
        splitKeyValue(stripLeadingBullets(line)) != nil
    }

    private static func splitKeyValue(_ line: String) -> (String, String)? {
        guard let colonIdx = findKeySeparatorIndex(line), colonIdx > line.startIndex else { return nil }
        let key = String(line[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        let val = String(line[line.index(after: colonIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.count <= 24 else { return nil }
        return (key, val)
    }

    private static func findKeySeparatorIndex(_ line: String) -> String.Index? {
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == "：" { return idx }
            if ch == ":" {
                let next1 = line.index(after: idx)
                if next1 < line.endIndex, line[next1] == "/" {
                    let next2 = line.index(after: next1)
                    if next2 < line.endIndex, line[next2] == "/" {
                        idx = line.index(after: idx)
                        continue
                    }
                }
                let left = String(line[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
                if left.contains(".") && !left.contains(" ") {
                    idx = line.index(after: idx)
                    continue
                }
                return idx
            }
            idx = line.index(after: idx)
        }
        return nil
    }

    private static func matchesAnyKey(_ keyClean: String, _ keyNoDigits: String, _ candidates: [String]) -> Bool {
        candidates.contains { cand in
            keyClean == cand || keyNoDigits == cand || keyClean.hasPrefix(cand) || keyClean.hasSuffix(cand)
        }
    }

    private static func allMatches(_ regex: NSRegularExpression, in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = regex.firstMatch(in: text, range: range), let r = Range(m.range, in: text) else { return nil }
        return String(text[r])
    }

    private static func fullMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        guard let m = regex.firstMatch(in: text, range: range) else { return false }
        return m.range.location == 0 && m.range.length == range.length
    }

    private static func replaceRegex(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}
