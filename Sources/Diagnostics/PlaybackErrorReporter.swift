import Foundation
import UIKit

/// 测试期诊断上报开关（仅 0.5.x 测试期间开启，正式发布前改为 false）。
enum LgDiagnosticsSwitches {
    static let enableTestTimingReports: Bool = true
}

/// 按本机最近一小时的发送次数限频，只持久化时间戳，不保存账号、令牌或报告内容。
/// 服务端按账号共享 20 次，其他设备先用完时以 HTTP 429 为准。
final class TimingBudget: @unchecked Sendable {
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let window: TimeInterval = 3600
    private let key = "lg.diagnostics.hourly.v1"
    private let limitedKey = "lg.diagnostics.limited.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func reserve(_ exceptionClass: String, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let limited = defaults.double(forKey: limitedKey)
        if limited > 0, limited <= now, now - limited < window { return false }

        var history = defaults.dictionary(forKey: key) as? [String: [Double]] ?? [:]
        history = history.mapValues { $0.filter { $0 <= now && now - $0 < window } }
        let total = history.values.reduce(0) { $0 + $1.count }
        guard total < 20 else { return false }
        if exceptionClass != "IOSPlaybackError" {
            // 计时最多占 16 次，详情、拖动各只采样 1 次。错误可用全部剩余额度。
            let timing = total - (history["IOSPlaybackError"]?.count ?? 0)
            guard timing < 16 else { return false }
            if exceptionClass != "IOSStartupTiming", history[exceptionClass]?.isEmpty == false {
                return false
            }
        }
        history[exceptionClass, default: []].append(now)
        defaults.set(history, forKey: key)
        return true
    }

    func recordRateLimit(now: TimeInterval = Date().timeIntervalSince1970) {
        lock.lock()
        defer { lock.unlock() }
        defaults.set(now, forKey: limitedKey)
    }
}

/// Q1/R1/R3：真机播放失败、起播耗时与详情页跳转耗时诊断采集与 `/lgroom/crash` 上报器。
/// - 始终开启（不依赖 `-e2e-reset`），仅在内存中保留最近少量脱敏行；
/// - 绝不记录或上报 token、api_key、query 参数、Authorization 头或完整上游域名；
/// - 仅在存在流光画廊账号时向 `{galleryBaseUrl}/lgroom/crash` 上报（鉴权头与安卓 CrashGuard.kt 一致）。
final class PlaybackErrorReporter: @unchecked Sendable {
    static let shared = PlaybackErrorReporter()

    struct CrashPayload: Encodable, Sendable {
        let appVersion: String
        let versionCode: Int
        let androidSdk: Int
        let deviceModel: String
        let activity: String
        let exceptionClass: String
        let message: String
        let stack: String
    }

    private let lock = NSLock()
    private var proxyReqLines: [String] = []
    private var openTraceLines: [String] = []
    private var mpvWarnErrorLines: [String] = []

    private let maxProxyReqLines = 10
    private let maxOpenTraceLines = 10
    private let maxMpvLogLines = 10
    private let maxMessageChars = 300
    private let maxStackLines = 30

    private let budget = TimingBudget()
    private static let uploadSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8.0
        cfg.timeoutIntervalForResource = 10.0
        return URLSession(configuration: cfg)
    }()

    private init() {}

    func resetForNewPlayback() {
        lock.lock()
        proxyReqLines.removeAll()
        openTraceLines.removeAll()
        mpvWarnErrorLines.removeAll()
        lock.unlock()
    }

    func recordProxyReq(_ line: String) {
        let clean = Self.sanitizeText(line)
        guard !clean.isEmpty else { return }
        lock.lock()
        proxyReqLines.append(clean)
        if proxyReqLines.count > maxProxyReqLines {
            proxyReqLines.removeFirst(proxyReqLines.count - maxProxyReqLines)
        }
        lock.unlock()
    }

    func recordOpenTrace(_ line: String) {
        let clean = Self.sanitizeText(line)
        guard !clean.isEmpty else { return }
        lock.lock()
        openTraceLines.append(clean)
        if openTraceLines.count > maxOpenTraceLines {
            openTraceLines.removeFirst(openTraceLines.count - maxOpenTraceLines)
        }
        lock.unlock()
    }

    func recordMpvLog(level: String, prefix: String, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let lower = trimmed.lowercased()
        if lower.contains("http-header-fields") || lower.contains("x-emby-authorization") || lower.contains("x-emby-token") {
            return
        }
        let clean = Self.sanitizeText("mpv[\(level)] \(prefix): \(trimmed)")
        guard !clean.isEmpty else { return }
        lock.lock()
        mpvWarnErrorLines.append(clean)
        if mpvWarnErrorLines.count > maxMpvLogLines {
            mpvWarnErrorLines.removeFirst(mpvWarnErrorLines.count - maxMpvLogLines)
        }
        lock.unlock()
    }

    func snapshotLines() -> (proxyReqs: [String], openTraces: [String], mpvLogs: [String]) {
        lock.lock()
        defer { lock.unlock() }
        return (proxyReqLines, openTraceLines, mpvWarnErrorLines)
    }

    /// URL 脱敏：仅保留路径（绝不带 token/query/完整上游域名）；loopback 代理地址保留 `127.0.0.1:<port>/stream/<redacted>/<sess6>` 便于核对真机端口。
    /// 注意：严禁在此回调用 `sanitizeText`，否则在 iOS 16 下 `URL(string:)` 对含中文/特殊字符的 URL 返回 nil 时会触发无限递归栈溢出闪退。
    static func sanitizeURL(_ raw: String) -> String {
        let parsedURL = URL(string: raw)
            ?? raw.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap { URL(string: $0) }
        guard let url = parsedURL else {
            return "<redacted-url>"
        }
        let host = url.host?.lowercased() ?? ""
        if host == "127.0.0.1" || host == "localhost" {
            let portPart = url.port.map { ":\($0)" } ?? ""
            let segs = url.path.split(separator: "/").map(String.init)
            if segs.count >= 3 && segs[0] == "stream" {
                let sessPrefix = String(segs[2].prefix(6))
                return "http://127.0.0.1\(portPart)/stream/<redacted>/\(sessPrefix)"
            }
            return "http://127.0.0.1\(portPart)\(url.path)"
        }
        let path = url.path.isEmpty ? "/" : url.path
        return path
    }

    /// 脱敏任意日志行中的 URL、query 与常见令牌键值对。
    static func sanitizeText(_ text: String) -> String {
        var out = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")

        // 替换所有 http(s)://... URL
        if let regex = try? NSRegularExpression(pattern: #"https?://[^\s'"\])>}]+"#, options: []) {
            let ns = out as NSString
            let matches = regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let urlStr = ns.substring(with: match.range)
                let replacement = sanitizeURL(urlStr)
                out = (out as NSString).replacingCharacters(in: match.range, with: replacement)
            }
        }

        // 清除任何裸露的 query 串或 token/api_key 赋值
        out = out.replacingOccurrences(
            of: #"(?i)(api_key|token|x-emby-token|authorization)\s*[=:]\s*[^\s,&;\"']+"#,
            with: "$1=<redacted>",
            options: .regularExpression
        )
        out = out.replacingOccurrences(
            of: #"\?[^\s'"\])>}]+"#,
            with: "",
            options: .regularExpression
        )
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func buildPayload(
        appVersion: String,
        versionCode: Int,
        deviceModel: String,
        message: String,
        pstageLine: String,
        proxySummaryLine: String,
        extraLines: [String] = []
    ) -> CrashPayload {
        let snap = snapshotLines()
        var lines: [String] = []
        lines.append(Self.sanitizeText(pstageLine))
        lines.append(Self.sanitizeText(proxySummaryLine))
        for e in extraLines {
            let clean = Self.sanitizeText(e)
            if !clean.isEmpty { lines.append(clean) }
        }
        for r in snap.proxyReqs.suffix(8) {
            lines.append(r)
        }
        for o in snap.openTraces.suffix(8) {
            lines.append(o)
        }
        for m in snap.mpvLogs.suffix(10) {
            lines.append(m)
        }

        let trimmedLines = Array(lines.prefix(maxStackLines)).map { line -> String in
            line.count > 280 ? String(line.prefix(280)) : line
        }
        let cleanMsg = Self.sanitizeText(message)
        let boundedMsg = cleanMsg.count > maxMessageChars ? String(cleanMsg.prefix(maxMessageChars)) : cleanMsg

        return CrashPayload(
            appVersion: appVersion,
            versionCode: max(0, versionCode),
            androidSdk: 0,
            deviceModel: deviceModel,
            activity: "player",
            exceptionClass: "IOSPlaybackError",
            message: boundedMsg.isEmpty ? "IOSPlaybackError" : boundedMsg,
            stack: trimmedLines.joined(separator: "\n")
        )
    }

    /// 异步向 `{galleryBaseUrl}/lgroom/crash` 上报播放失败现场。
    /// 仅在存在流光画廊账号且非 E2E 自动化测试时发网。
    func uploadAsync(
        payload: CrashPayload,
        galleryToken: String?,
        appBuildCode: String
    ) {
        if E2ETraceBuffer.isEnabled {
            E2ETraceBuffer.recordPlayerDiag("[E2E] CRASHREPORT msg=\(payload.message)")
            return
        }
        guard let token = galleryToken, !token.isEmpty else { return }
        guard let url = URL(string: "\(ServerProfile.galleryBaseUrl)/lgroom/crash") else { return }
        guard let body = try? JSONEncoder().encode(payload) else { return }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        req.setValue(appBuildCode, forHTTPHeaderField: "X-LG-App-Version")
        req.httpBody = body

        Task.detached(priority: .utility) { [budget] in
            guard budget.reserve(payload.exceptionClass) else { return }
            do {
                let (_, resp) = try await Self.uploadSession.data(for: req)
                if let http = resp as? HTTPURLResponse {
                    if http.statusCode == 429 { budget.recordRateLimit() }
                    NSLog("[CrashReport] uploaded %@ status=%d", payload.exceptionClass, http.statusCode)
                }
            } catch {
                NSLog("[CrashReport] upload failed: %@", error.localizedDescription)
            }
        }
    }

    /// R1/R3：测试期耗时指标上报（IOSStartupTiming / IOSDetailPushTiming），仅在开关开启且存在画廊账号时发送。
    func uploadTestTimingAsync(
        exceptionClass: String,
        activity: String,
        appVersion: String,
        versionCode: Int,
        deviceModel: String,
        message: String,
        stackLines: [String],
        galleryToken: String?,
        appBuildCode: String
    ) {
        guard LgDiagnosticsSwitches.enableTestTimingReports else { return }
        let cleanMsg = Self.sanitizeText(message)
        let boundedMsg = cleanMsg.count > maxMessageChars ? String(cleanMsg.prefix(maxMessageChars)) : cleanMsg
        let cleanStack = Array(stackLines.prefix(maxStackLines))
            .map { Self.sanitizeText($0) }
            .filter { !$0.isEmpty }
            .map { $0.count > 280 ? String($0.prefix(280)) : $0 }
            .joined(separator: "\n")
        let payload = CrashPayload(
            appVersion: appVersion,
            versionCode: max(0, versionCode),
            androidSdk: 0,
            deviceModel: deviceModel,
            activity: activity,
            exceptionClass: exceptionClass,
            message: boundedMsg.isEmpty ? exceptionClass : boundedMsg,
            stack: cleanStack
        )
        uploadAsync(payload: payload, galleryToken: galleryToken, appBuildCode: appBuildCode)
    }
}
