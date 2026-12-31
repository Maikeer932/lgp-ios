import Foundation
import Network
import Security

/// 本地 loopback HTTP 中转代理：
/// - 使用 Network.framework `NWListener` 监听 `127.0.0.1` 随机端口 + 随机路径令牌（开启 TCP_NODELAY）；
/// - 保留详情页 1.5MB 头部预热与 302 最终直链缓存，确保冷起播零等待；
/// - 正片长流走原生 `NWConnection` + TLS ALPN 强制 `http/1.1` 单条连续流双缓冲透传（与 SenPlayer / mpv 直连同协议栈，绕开 Apple URLSession HTTP/2 流控窗口 10MB/s 限速，峰值内存 < 1MB）；
/// - 异常环境自动无缝回退 URLSession 单流兜底；支持 HEAD 本地直回、401/403/410 换新 PlaybackInfo 与拖动/切集毫秒级取消。
final class LocalStreamProxy: @unchecked Sendable {
    static let shared = LocalStreamProxy()

    struct SessionConfig {
        let sessionId: String
        let itemId: String
        let cacheKey: String
        var upstreamURL: URL
        let headers: [String: String]
        let isGallery: Bool
        let knownTotalLength: Int64?
        let indexCache: MP4IndexCache?
        let diskCache: LocalStreamDiskCache?
        let diskProducer: SingleDiskStreamProducer?
        let refreshCallback: (@Sendable () async -> URL?)?
        let onFallbackDirect: (@Sendable () -> Void)?
        let onFirstByte: (@Sendable () -> Void)?
        let onRangeFirstByte: (@Sendable (_ reqStart: Int64, _ isNewUpstream: Bool) -> Void)?
    }

    enum ProxyProbeResult: String {
        case ok
        case rebuilt
        case fail
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.liuguang.localstreamproxy", qos: .userInitiated, attributes: .concurrent)
    private let authToken = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    private var listener: NWListener?
    private var listenPort: UInt16 = 0
    private var listenerGeneration: UInt64 = 0
    private var listeningTask: Task<UInt16, Never>?
    private var consecutiveAutoRebuildCount: Int = 0
    private var lastAutoRebuildUptime: TimeInterval = 0
    private var sessions: [String: SessionConfig] = [:]
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]
    private var activeUpstreamTasks: [ObjectIdentifier: URLSessionTask] = [:]
    private var sessionActiveConns: [String: [ObjectIdentifier: NWConnection]] = [:]
    private var sessionActiveTasks: [String: [ObjectIdentifier: URLSessionTask]] = [:]
    private var sessionActiveRelays: [String: [ObjectIdentifier: UpstreamChunkRelay]] = [:]
    private var sessionActiveRelayOffsets: [String: [ObjectIdentifier: Int64]] = [:]
    private var connActiveRelays: [ObjectIdentifier: UpstreamChunkRelay] = [:]
    private var sessionActiveStreamers: [String: [ObjectIdentifier: Http11DirectStreamRelay]] = [:]
    private var sessionActiveStreamerOffsets: [String: [ObjectIdentifier: Int64]] = [:]
    private var connActiveStreamers: [ObjectIdentifier: Http11DirectStreamRelay] = [:]
    private var connSessionIds: [ObjectIdentifier: String] = [:]
    private var consecutiveTimeoutsByItem: [String: Int] = [:]
    private var upstreamBytesByItem: [String: Int64] = [:]
    private var resumeWarm: InFlightHeadPrewarm?
    private var inflightHeadPrewarms: [String: InFlightHeadPrewarm] = [:]
    private var prewarmStartedAtByItem: [String: TimeInterval] = [:]
    private var prewarmCompletedAtByItem: [String: TimeInterval] = [:]
    private let rangeCache: ShortTermRangeCache

    private lazy var upstreamSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.multipathServiceType = .none
        cfg.timeoutIntervalForRequest = 60.0
        cfg.timeoutIntervalForResource = 0
        cfg.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: cfg)
    }()

    init(rangeCache: ShortTermRangeCache = .shared) {
        self.rangeCache = rangeCache
    }

    /// 异步确保 127.0.0.1 随机端口监听就绪（绝不在主线程使用 semaphore 阻塞）。
    @discardableResult
    func ensureListening() async -> UInt16 {
        lock.lock()
        if let existing = listener, existing.state == .ready, listenPort > 0 {
            let port = listenPort
            lock.unlock()
            return port
        }
        if let inFlight = listeningTask {
            lock.unlock()
            return await inFlight.value
        }
        let task = startNewListenerLocked()
        lock.unlock()
        return await task.value
    }

    /// S1：无条件 cancel 旧 listener 并新建监听（切回前台、探测失败或 listener failed/waiting 时调用）。
    @discardableResult
    func rebuildListener() async -> UInt16 {
        lock.lock()
        let task = startNewListenerLocked()
        lock.unlock()
        return await task.value
    }

    /// 必须在持有 `lock` 时调用；先递增 generation 并清理旧 listener，再启动新 NWListener。
    private func startNewListenerLocked() -> Task<UInt16, Never> {
        listenerGeneration &+= 1
        let gen = listenerGeneration
        let oldListener = listener
        listener = nil
        listenPort = 0
        listeningTask = nil

        if let oldListener {
            oldListener.stateUpdateHandler = nil
            oldListener.newConnectionHandler = nil
            oldListener.cancel()
        }

        let task = Task<UInt16, Never> { [weak self] in
            guard let self else { return 0 }
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcpOptions)
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

            guard let newListener = try? NWListener(using: params) else {
                self.lock.lock()
                if self.listenerGeneration == gen {
                    self.listeningTask = nil
                }
                self.lock.unlock()
                return 0
            }

            let resolvedPort: UInt16 = await withCheckedContinuation { cont in
                let resumeLock = NSLock()
                var resumed = false
                let resumeOnce: (UInt16) -> Void = { port in
                    resumeLock.lock()
                    let shouldResume = !resumed
                    resumed = true
                    resumeLock.unlock()
                    if shouldResume {
                        cont.resume(returning: port)
                    }
                }

                newListener.stateUpdateHandler = { [weak self] state in
                    guard let self else {
                        resumeOnce(0)
                        return
                    }
                    switch state {
                    case .ready:
                        let p = newListener.port?.rawValue ?? 0
                        self.lock.lock()
                        let isCurrent = (self.listener === newListener && self.listenerGeneration == gen)
                        if isCurrent {
                            self.listenPort = p
                            self.consecutiveAutoRebuildCount = 0
                        }
                        self.lock.unlock()
                        resumeOnce(isCurrent ? p : 0)
                    case .failed, .waiting:
                        var shouldAutoRebuild = false
                        var delayNs: UInt64 = 0
                        self.lock.lock()
                        if self.listener === newListener && self.listenerGeneration == gen {
                            self.listener = nil
                            self.listenPort = 0
                            let now = ProcessInfo.processInfo.systemUptime
                            if now - self.lastAutoRebuildUptime > 3.0 {
                                self.consecutiveAutoRebuildCount = 0
                            }
                            self.consecutiveAutoRebuildCount += 1
                            self.lastAutoRebuildUptime = now
                            shouldAutoRebuild = true
                            if self.consecutiveAutoRebuildCount > 5 {
                                delayNs = 500_000_000
                            }
                        }
                        self.lock.unlock()
                        resumeOnce(0)
                        if shouldAutoRebuild {
                            newListener.stateUpdateHandler = nil
                            newListener.newConnectionHandler = nil
                            newListener.cancel()
                            Task.detached(priority: .userInitiated) { [weak self] in
                                if delayNs > 0 {
                                    try? await Task.sleep(nanoseconds: delayNs)
                                }
                                _ = await self?.rebuildListener()
                            }
                        }
                    case .cancelled:
                        self.lock.lock()
                        if self.listener === newListener {
                            self.listener = nil
                            self.listenPort = 0
                        }
                        self.lock.unlock()
                        resumeOnce(0)
                    default:
                        break
                    }
                }

                newListener.newConnectionHandler = { [weak self] conn in
                    self?.handleConnection(conn)
                }

                self.lock.lock()
                if self.listenerGeneration != gen {
                    self.lock.unlock()
                    newListener.stateUpdateHandler = nil
                    newListener.newConnectionHandler = nil
                    newListener.cancel()
                    resumeOnce(0)
                    return
                }
                self.listener = newListener
                self.lock.unlock()
                newListener.start(queue: self.queue)

                self.queue.asyncAfter(deadline: .now() + 2.0) {
                    resumeOnce(0)
                }
            }

            self.lock.lock()
            let finalPort: UInt16
            if self.listenerGeneration == gen {
                finalPort = self.listenPort > 0 ? self.listenPort : resolvedPort
                self.listeningTask = nil
            } else {
                finalPort = self.listenPort
            }
            self.lock.unlock()
            return finalPort
        }
        listeningTask = task
        return task
    }

    /// 查询当前 listener 状态与端口（用于每次 loadfile 前自检与 [E2E] PROXY 日志）。
    func listenerStatus() -> (state: String, port: UInt16) {
        lock.lock()
        let curListener = listener
        let curPort = listenPort
        lock.unlock()
        guard let curListener else {
            return ("none", 0)
        }
        let stateStr: String
        switch curListener.state {
        case .ready: stateStr = "ready"
        case .setup: stateStr = "setup"
        case .waiting: stateStr = "waiting"
        case .failed: stateStr = "failed"
        case .cancelled: stateStr = "cancelled"
        @unknown default: stateStr = "unknown"
        }
        return (stateStr, curPort)
    }

    /// S1：App 每次回到前台（scenePhase 变为 .active）都无条件 cancel 旧 listener 再新建一个，不信任旧 state。
    func ensureListeningOnForeground() {
        Task.detached(priority: .userInitiated) { [weak self] in
            _ = await self?.rebuildListener()
        }
    }

    /// S1：使用 NWConnection 对 127.0.0.1:port 做真实 TCP 连通探测，最多等待 timeoutMs（默认 300ms）。
    func probeLoopbackPort(_ port: UInt16, timeoutMs: Int = 300) async -> Bool {
        guard port > 0, let nwPort = NWEndpoint.Port(rawValue: port) else {
            return false
        }
        let conn = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        return await withCheckedContinuation { cont in
            let resumeLock = NSLock()
            var resumed = false
            let finish: (Bool) -> Void = { ok in
                resumeLock.lock()
                let shouldResume = !resumed
                resumed = true
                resumeLock.unlock()
                guard shouldResume else { return }
                conn.stateUpdateHandler = nil
                conn.cancel()
                cont.resume(returning: ok)
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed, .cancelled, .waiting:
                    // 127.0.0.1 端口未监听时 Network.framework 会立即进入 .waiting(ECONNREFUSED) 或 .failed
                    finish(false)
                default:
                    break
                }
            }
            conn.start(queue: self.queue)

            let boundedMs = max(50, timeoutMs)
            self.queue.asyncAfter(deadline: .now() + .milliseconds(boundedMs)) {
                finish(false)
            }
        }
    }

    /// S1：每次 loadfile 前做真实连通探测；连不上立即重建 listener 再探测一次，仍失败返回 .fail。
    func ensureReachableListening(probeTimeoutMs: Int = 300) async -> (port: UInt16, probe: ProxyProbeResult, probeMs: Int) {
        let startUptime = ProcessInfo.processInfo.systemUptime
        let elapsed: () -> Int = {
            max(0, Int(((ProcessInfo.processInfo.systemUptime - startUptime) * 1000.0).rounded()))
        }

        let port1 = await ensureListening()
        if port1 > 0, await probeLoopbackPort(port1, timeoutMs: probeTimeoutMs) {
            return (port1, .ok, elapsed())
        }

        let port2 = await rebuildListener()
        if port2 > 0, await probeLoopbackPort(port2, timeoutMs: probeTimeoutMs) {
            return (port2, .rebuilt, elapsed())
        }

        return (0, .fail, elapsed())
    }

    /// 注册一个直放代理会话，返回 `http://127.0.0.1:<port>/stream/<token>/<sessionId>`。
    func registerSession(
        itemId: String,
        upstreamURL: URL,
        headers: [String: String],
        isGallery: Bool,
        knownTotalLength: Int64? = nil,
        container: String? = nil,
        diskCacheMaxBytes: Int64 = 0,
        preferredPort: UInt16? = nil,
        refreshCallback: (@Sendable () async -> URL?)? = nil,
        onFallbackDirect: (@Sendable () -> Void)? = nil,
        onFirstByte: (@Sendable () -> Void)? = nil,
        onRangeFirstByte: (@Sendable (_ reqStart: Int64, _ isNewUpstream: Bool) -> Void)? = nil
    ) async -> URL? {
        let port: UInt16
        if let preferredPort, preferredPort > 0 {
            port = preferredPort
        } else {
            port = await ensureListening()
        }
        guard port > 0 else { return nil }
        let sessionId = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let resolvedTotal: Int64? = (knownTotalLength ?? 0) > 0 ? knownTotalLength : nil
        let diskCache: LocalStreamDiskCache? = diskCacheMaxBytes >= 16 * 1024 * 1024
            ? LocalStreamDiskCache(
                itemId: itemId,
                sessionId: sessionId,
                maxBytes: diskCacheMaxBytes,
                knownTotalLength: resolvedTotal
            )
            : nil
        let diskProducer: SingleDiskStreamProducer? = diskCache.map { dc in
            SingleDiskStreamProducer(
                diskCache: dc,
                baseURL: upstreamURL,
                headers: headers,
                refreshCallback: refreshCallback,
                onBytesRead: { [weak self] n in
                    self?.addUpstreamBytes(n, itemId: itemId)
                },
                onFirstByte: {
                    onFirstByte?()
                },
                isSessionActive: { [weak self] in
                    self?.isSessionActive(sessionId) ?? false
                }
            )
        }
        let cfg = SessionConfig(
            sessionId: sessionId,
            itemId: itemId,
            cacheKey: itemId,
            upstreamURL: upstreamURL,
            headers: headers,
            isGallery: isGallery,
            knownTotalLength: resolvedTotal,
            indexCache: container?.lowercased() == "mp4" ? MP4IndexCache() : nil,
            diskCache: diskCache,
            diskProducer: diskProducer,
            refreshCallback: refreshCallback,
            onFallbackDirect: onFallbackDirect,
            onFirstByte: onFirstByte,
            onRangeFirstByte: onRangeFirstByte
        )
        lock.lock()
        consecutiveTimeoutsByItem[itemId] = 0
        upstreamBytesByItem[itemId] = 0
        sessions[sessionId] = cfg
        var evictedSessions: [SessionConfig] = []
        if sessions.count > 8 {
            let excess = sessions.keys.filter { $0 != sessionId }.prefix(sessions.count - 8)
            for k in excess {
                if let old = sessions.removeValue(forKey: k) {
                    evictedSessions.append(old)
                }
            }
        }
        lock.unlock()
        for old in evictedSessions {
            old.diskProducer?.cancel()
            old.diskCache?.close()
        }
        return URL(string: "http://127.0.0.1:\(port)/stream/\(authToken)/\(sessionId)")
    }

    /// 切集/重开/退出前中止全部旧的上游连接与本地连接（绝不停 listener）。
    /// - Parameter clearSessions: 退出播放器或切回直连时传 true，立即作废全部旧会话，防止 mpv 异步 quit 完成前继续发新 Range 请求复活上游流。
    func abortActiveUpstreams(clearSessions: Bool = false) {
        lock.lock()
        var closedSessions: [SessionConfig] = []
        if clearSessions {
            closedSessions = Array(sessions.values)
            sessions.removeAll()
        }
        let tasks = Array(activeUpstreamTasks.values)
        activeUpstreamTasks.removeAll()
        sessionActiveTasks.removeAll()
        let relays = Array(connActiveRelays.values) + sessionActiveRelays.values.flatMap { Array($0.values) }
        connActiveRelays.removeAll()
        sessionActiveRelays.removeAll()
        sessionActiveRelayOffsets.removeAll()
        let streamers = Array(connActiveStreamers.values) + sessionActiveStreamers.values.flatMap { Array($0.values) }
        connActiveStreamers.removeAll()
        sessionActiveStreamers.removeAll()
        sessionActiveStreamerOffsets.removeAll()
        let conns = Array(activeConnections.values)
        activeConnections.removeAll()
        sessionActiveConns.removeAll()
        connSessionIds.removeAll()
        let heads = Array(inflightHeadPrewarms.values) + [resumeWarm].compactMap { $0 }
        resumeWarm = nil
        inflightHeadPrewarms.removeAll()
        lock.unlock()

        for s in closedSessions {
            s.diskProducer?.cancel()
            s.diskCache?.close()
        }
        for r in relays { r.cancelActiveTask() }
        for st in streamers { st.cancel() }
        for t in tasks { t.cancel() }
        for c in conns { c.cancel() }
        for h in heads { h.cancel() }
    }

    func discardPrewarm(itemId: String) {
        lock.lock()
        let head = inflightHeadPrewarms.removeValue(forKey: itemId)
        let window = resumeWarm?.itemId == itemId ? resumeWarm : nil
        if window != nil { resumeWarm = nil }
        lock.unlock()
        head?.cancel()
        window?.cancel()
    }

    /// S3：开始播放某部片时，取消其他影片的残留预热任务，但保留当前影片正在进行的头部预热以便直接接管。
    func cancelPrewarms(exceptItemId: String) {
        lock.lock()
        var headsToCancel: [InFlightHeadPrewarm] = []
        if let warm = resumeWarm, warm.itemId != exceptItemId {
            headsToCancel.append(warm)
            resumeWarm = nil
        }
        for (k, v) in inflightHeadPrewarms where k != exceptItemId {
            headsToCancel.append(v)
        }
        inflightHeadPrewarms = inflightHeadPrewarms.filter { $0.key == exceptItemId }
        lock.unlock()

        for h in headsToCancel { h.cancel() }
    }

    /// S4：用户拖动进度条时，立刻取消该影片的旧上游连接、预连任务与本地旧连接（不删 session、不停 listener），确保新位置请求零排队直发上游。
    func cancelSessionUpstreamsForSeek(itemId: String) {
        lock.lock()
        let matchingSessionIds = sessions.values.filter { $0.itemId == itemId }.map(\.sessionId)
        var relaysToCancel: [UpstreamChunkRelay] = []
        var streamersToCancel: [Http11DirectStreamRelay] = []
        var tasksToCancel: [URLSessionTask] = []
        var connsToCancel: [NWConnection] = []
        for sid in matchingSessionIds {
            if let rMap = sessionActiveRelays.removeValue(forKey: sid) {
                relaysToCancel.append(contentsOf: rMap.values)
            }
            sessionActiveRelayOffsets.removeValue(forKey: sid)
            if let sMap = sessionActiveStreamers.removeValue(forKey: sid) {
                streamersToCancel.append(contentsOf: sMap.values)
            }
            sessionActiveStreamerOffsets.removeValue(forKey: sid)
            if let tMap = sessionActiveTasks.removeValue(forKey: sid) {
                for (k, t) in tMap {
                    activeUpstreamTasks.removeValue(forKey: k)
                    tasksToCancel.append(t)
                }
            }
            if let cMap = sessionActiveConns.removeValue(forKey: sid) {
                for (ck, c) in cMap {
                    activeConnections.removeValue(forKey: ck)
                    connSessionIds.removeValue(forKey: ck)
                    if let r = connActiveRelays.removeValue(forKey: ck) {
                        relaysToCancel.append(r)
                    }
                    if let st = connActiveStreamers.removeValue(forKey: ck) {
                        streamersToCancel.append(st)
                    }
                    connsToCancel.append(c)
                }
            }
        }
        lock.unlock()
        discardPrewarm(itemId: itemId)

        for r in relaysToCancel { r.cancelActiveTask() }
        for st in streamersToCancel { st.cancel() }
        for t in tasksToCancel { t.cancel() }
        for c in connsToCancel { c.cancel() }
    }

    /// S4：新 Range 请求到达时，立刻清理同会话下处于回压挂起状态或距离新起点过远的旧上游连接（避免连续拖拽留下多条上游流抢带宽，同时不误杀起播时的头/尾元信息探测）。
    private func cancelDistantOrSuspendedRelays(forSession sessionId: String, newStart: Int64, thresholdBytes: Int64 = 4 * 1024 * 1024) {
        lock.lock()
        var toCancel: [UpstreamChunkRelay] = []
        var streamersToCancel: [Http11DirectStreamRelay] = []
        if var rMap = sessionActiveRelays[sessionId] {
            var oMap = sessionActiveRelayOffsets[sessionId] ?? [:]
            for (key, relay) in rMap {
                let oldStart = oMap[key] ?? 0
                let isDistantSeek = (newStart > 4 * 1024 * 1024 || oldStart > 4 * 1024 * 1024) && (abs(oldStart - newStart) >= thresholdBytes)
                if relay.isCurrentlySuspended || isDistantSeek {
                    toCancel.append(relay)
                    rMap.removeValue(forKey: key)
                    oMap.removeValue(forKey: key)
                }
            }
            sessionActiveRelays[sessionId] = rMap
            sessionActiveRelayOffsets[sessionId] = oMap
        }
        if var sMap = sessionActiveStreamers[sessionId] {
            var soMap = sessionActiveStreamerOffsets[sessionId] ?? [:]
            for (key, streamer) in sMap {
                let oldStart = soMap[key] ?? 0
                let isDistant = abs(oldStart - newStart) >= thresholdBytes
                if isDistant {
                    streamersToCancel.append(streamer)
                    sMap.removeValue(forKey: key)
                    soMap.removeValue(forKey: key)
                }
            }
            sessionActiveStreamers[sessionId] = sMap
            sessionActiveStreamerOffsets[sessionId] = soMap
        }
        lock.unlock()

        for r in toCancel {
            r.cancelActiveTask()
        }
        for st in streamersToCancel {
            st.cancel()
        }
    }

    /// S3：查询指定影片在点播放瞬间的预热状态（done / inflight / none）与已启动耗时（ms）。
    func prewarmStatus(for itemId: String) -> (state: String, ageMs: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let inflight = inflightHeadPrewarms[itemId]
        let startedAt = prewarmStartedAtByItem[itemId]
        let completedAt = prewarmCompletedAtByItem[itemId]
        lock.unlock()

        let prewarmerAge = PlaybackPrewarmer.shared.prewarmAgeMs(for: itemId)
        let localAge = startedAt.map { max(0, Int(((now - $0) * 1000.0).rounded())) } ?? -1
        let ageMs = prewarmerAge >= 0 ? prewarmerAge : localAge

        if let inflight {
            let snap = inflight.snapshotState()
            if !snap.finished {
                return ("inflight", ageMs)
            }
            if !snap.failed && snap.bytesReceived > 0 {
                return ("done", ageMs)
            }
        }
        if completedAt != nil || rangeCache.read(cacheKey: itemId, offset: 0, maxLength: 1) != nil {
            return ("done", ageMs)
        }
        if prewarmerAge >= 0 {
            return ("inflight", prewarmerAge)
        }
        return ("none", -1)
    }

    private func activeHeadPrewarm(for itemId: String) -> InFlightHeadPrewarm? {
        lock.lock()
        defer { lock.unlock() }
        return inflightHeadPrewarms[itemId]
    }

    /// P0 验收快照：返回当前仍存活的上游任务数，以及该影片本轮累计从上游读到的真实字节数。
    func diagnosticsSnapshot(itemId: String) -> (activeCount: Int, bytesTotal: Int64) {
        lock.lock()
        defer { lock.unlock() }
        return (activeUpstreamTasks.count, upstreamBytesByItem[itemId] ?? 0)
    }

    /// 同步播放进度给磁盘缓存生产者（对齐 MPV `demuxer-readahead-secs=90`，超前 90s 自动断连让 Wi-Fi 休眠降发热）。
    func updateDiskCachePlaybackProgress(itemId: String, fraction: Double, durationSec: Double) {
        lock.lock()
        let producer = sessions.values.first(where: { $0.itemId == itemId && $0.diskProducer != nil })?.diskProducer
        lock.unlock()
        producer?.updatePlaybackProgress(fraction: fraction, durationSec: durationSec)
    }

    /// 返回当前影片磁盘大缓存从 `approxFraction` 所在字节起的连续已缓存进度比例（0...1），未启用返回 nil。
    func diskCacheBufferFraction(itemId: String, approxFraction: Double) -> Double? {
        lock.lock()
        let matched = sessions.values.first(where: { $0.itemId == itemId && $0.diskCache != nil })
        lock.unlock()
        guard let dc = matched?.diskCache,
              let total = dc.currentTotalLength() ?? matched?.knownTotalLength,
              total > 0 else {
            return nil
        }
        let clampedFrac = min(max(approxFraction, 0.0), 1.0)
        let probeOffset = Int64(Double(total) * clampedFrac)
        var cachedEnd = dc.contiguousCachedEnd(from: probeOffset)
        // 若起播头部由 rangeCache 命中导致前 2MB 尚未落盘，容错探测 2MB 后的主连续缓存段
        if cachedEnd <= probeOffset && probeOffset < 4 * 1024 * 1024 {
            let headSkipEnd = dc.contiguousCachedEnd(from: 2 * 1024 * 1024)
            if headSkipEnd > 2 * 1024 * 1024 {
                cachedEnd = headSkipEnd
            }
        }
        guard cachedEnd > probeOffset else { return nil }
        return min(1.0, Double(cachedEnd) / Double(total))
    }

    private func addUpstreamBytes(_ count: Int64, itemId: String) {
        guard count > 0 else { return }
        lock.lock()
        upstreamBytesByItem[itemId, default: 0] += count
        lock.unlock()
    }

    /// P2：统计当前被背压挂起（suspended）的上游转发任务数，供 PROXYREQ 诊断使用。
    private func suspendedRelayCount() -> Int {
        lock.lock()
        let relays = Array(connActiveRelays.values)
        lock.unlock()
        return relays.reduce(0) { $0 + ($1.isCurrentlySuspended ? 1 : 0) }
    }

    private func isSessionActive(_ sessionId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return sessions[sessionId] != nil
    }

    private func isConnectionActive(_ conn: NWConnection) -> Bool {
        let key = ObjectIdentifier(conn)
        lock.lock()
        defer { lock.unlock() }
        return activeConnections[key] != nil
    }

    private func bindPendingRelay(_ relay: UpstreamChunkRelay, sessionId: String, conn: NWConnection, startOffset: Int64) {
        let relayKey = ObjectIdentifier(relay)
        let connKey = ObjectIdentifier(conn)
        lock.lock()
        var rMap = sessionActiveRelays[sessionId] ?? [:]
        rMap[relayKey] = relay
        sessionActiveRelays[sessionId] = rMap
        var oMap = sessionActiveRelayOffsets[sessionId] ?? [:]
        oMap[relayKey] = startOffset
        sessionActiveRelayOffsets[sessionId] = oMap
        connActiveRelays[connKey] = relay
        lock.unlock()
    }

    private func bindRelay(_ relay: UpstreamChunkRelay, task: URLSessionTask, sessionId: String, conn: NWConnection, startOffset: Int64) {
        let taskKey = ObjectIdentifier(task)
        let relayKey = ObjectIdentifier(relay)
        let connKey = ObjectIdentifier(conn)
        lock.lock()
        activeUpstreamTasks[taskKey] = task
        var tMap = sessionActiveTasks[sessionId] ?? [:]
        tMap[taskKey] = task
        sessionActiveTasks[sessionId] = tMap
        var rMap = sessionActiveRelays[sessionId] ?? [:]
        rMap[relayKey] = relay
        sessionActiveRelays[sessionId] = rMap
        var oMap = sessionActiveRelayOffsets[sessionId] ?? [:]
        oMap[relayKey] = startOffset
        sessionActiveRelayOffsets[sessionId] = oMap
        connActiveRelays[connKey] = relay
        lock.unlock()
    }

    private func unbindRelay(_ relay: UpstreamChunkRelay, task: URLSessionTask?, sessionId: String, conn: NWConnection) {
        let relayKey = ObjectIdentifier(relay)
        let connKey = ObjectIdentifier(conn)
        lock.lock()
        if let task {
            let taskKey = ObjectIdentifier(task)
            activeUpstreamTasks.removeValue(forKey: taskKey)
            sessionActiveTasks[sessionId]?.removeValue(forKey: taskKey)
        }
        sessionActiveRelays[sessionId]?.removeValue(forKey: relayKey)
        sessionActiveRelayOffsets[sessionId]?.removeValue(forKey: relayKey)
        if connActiveRelays[connKey] === relay {
            connActiveRelays.removeValue(forKey: connKey)
        }
        lock.unlock()
    }

    private func bindStreamer(_ streamer: Http11DirectStreamRelay, sessionId: String, conn: NWConnection, startOffset: Int64) {
        let streamerKey = ObjectIdentifier(streamer)
        let connKey = ObjectIdentifier(conn)
        lock.lock()
        var sMap = sessionActiveStreamers[sessionId] ?? [:]
        sMap[streamerKey] = streamer
        sessionActiveStreamers[sessionId] = sMap
        var oMap = sessionActiveStreamerOffsets[sessionId] ?? [:]
        oMap[streamerKey] = startOffset
        sessionActiveStreamerOffsets[sessionId] = oMap
        connActiveStreamers[connKey] = streamer
        lock.unlock()
    }

    private func unbindStreamer(_ streamer: Http11DirectStreamRelay, sessionId: String, conn: NWConnection) {
        let streamerKey = ObjectIdentifier(streamer)
        let connKey = ObjectIdentifier(conn)
        lock.lock()
        sessionActiveStreamers[sessionId]?.removeValue(forKey: streamerKey)
        sessionActiveStreamerOffsets[sessionId]?.removeValue(forKey: streamerKey)
        if connActiveStreamers[connKey] === streamer {
            connActiveStreamers.removeValue(forKey: connKey)
        }
        lock.unlock()
    }

    private func cancelRelay(for conn: NWConnection) {
        let connKey = ObjectIdentifier(conn)
        lock.lock()
        let relay = connActiveRelays.removeValue(forKey: connKey)
        let streamer = connActiveStreamers.removeValue(forKey: connKey)
        lock.unlock()
        relay?.cancelActiveTask()
        streamer?.cancel()
    }

    private func emitProxyReq(_ line: String) {
        E2ETraceBuffer.recordPlayerDiag(line)
        PlaybackErrorReporter.shared.recordProxyReq(line)
    }

    private func emitOpenTrace(_ line: String) {
        E2ETraceBuffer.recordPlayerDiag(line)
        PlaybackErrorReporter.shared.recordOpenTrace(line)
    }

    private func recordFirstByteSuccess(session: SessionConfig, reqStart: Int64 = 0, isNewUpstream: Bool = false) {
        lock.lock()
        consecutiveTimeoutsByItem[session.itemId] = 0
        lock.unlock()
        session.onFirstByte?()
        session.onRangeFirstByte?(reqStart, isNewUpstream)
    }

    /// P1 兜底：记录一次 3 秒首字节超时；同一部片连续 2 次超时触发直连回退。
    private func recordFirstByteTimeout(session: SessionConfig) {
        lock.lock()
        let nextCount = (consecutiveTimeoutsByItem[session.itemId] ?? 0) + 1
        consecutiveTimeoutsByItem[session.itemId] = nextCount
        lock.unlock()
        if nextCount >= 2 {
            session.onFallbackDirect?()
        }
    }

    /// 单流 1.5MB 头部预热（进详情页提前拉取头部并顺带解析 302 最终直链；点播瞬间无缝接管）。
    func prewarmHead(
        itemId: String,
        streamURL: URL,
        redirectCacheKey: String? = nil,
        headers: [String: String],
        totalLength: Int64?,
        etag: String?,
        lastModified: String?,
        container: String? = nil,
        isResume: Bool = false,
        resumeRange: ClosedRange<Int64>? = nil
    ) {
        _ = container
        let baseHeadBytes: Int64 = 1536 * 1024
        let headTarget: Int64
        if let totalLength, totalLength > 0 {
            headTarget = min(baseHeadBytes, totalLength)
        } else {
            headTarget = baseHeadBytes
        }
        let cacheKeyForRedirect = redirectCacheKey ?? streamURL.absoluteString
        let effectiveURL = PlaybackPrewarmer.shared.redirectCache.get(key: cacheKeyForRedirect)?.finalURL ?? streamURL

        // 仅保留一份短期续播窗口。优先下载文件头，真实播放永远不等估算窗口。
        let window = resumeRange.map { range in
            InFlightHeadPrewarm(itemId: itemId, streamURL: effectiveURL,
                redirectCacheKey: cacheKeyForRedirect, headers: headers, rangeStart: range.lowerBound,
                headEndInclusive: range.upperBound, initialTotalLength: totalLength,
                initialEtag: etag, initialLastModified: lastModified,
                onCompleted: { _, _, _, _, _ in })
        }
        lock.lock()
        let oldWindow = resumeWarm
        resumeWarm = window
        lock.unlock()
        oldWindow?.cancel()

        if let totalLength, totalLength > 0,
           let cachedHead = rangeCache.read(cacheKey: itemId, offset: 0, maxLength: Int(headTarget)),
           Int64(cachedHead.count) >= headTarget {
            lock.lock()
            prewarmCompletedAtByItem[itemId] = ProcessInfo.processInfo.systemUptime
            lock.unlock()
            window?.start()
            return
        }

        let headPrewarm = InFlightHeadPrewarm(
            itemId: itemId,
            streamURL: effectiveURL,
            redirectCacheKey: cacheKeyForRedirect,
            headers: headers,
            headEndInclusive: headTarget - 1,
            initialTotalLength: totalLength,
            initialEtag: etag,
            initialLastModified: lastModified,
            onCompleted: { [weak self, weak window] data, resolvedTotal, resolvedEtag, resolvedLastMod, succeeded in
                guard let self else { return }
                if succeeded && !data.isEmpty {
                    let finalTotal = resolvedTotal ?? totalLength ?? Int64(data.count)
                    self.rangeCache.write(
                        cacheKey: itemId,
                        offset: 0,
                        data: data,
                        totalLength: finalTotal,
                        etag: resolvedEtag ?? etag,
                        lastModified: resolvedLastMod ?? lastModified
                    )
                    self.lock.lock()
                    self.prewarmCompletedAtByItem[itemId] = ProcessInfo.processInfo.systemUptime
                    self.lock.unlock()
                    if let window, PlaybackPrewarmer.shared.prewarmAgeMs(for: itemId) >= 0 {
                        window.start()
                    }
                }
                self.emitOpenTrace("[E2E] OPENTRACE proxy prewarm head=\(data.count) resume=\(isResume ? 1 : 0) ok=\(succeeded ? 1 : 0)")
            }
        )

        lock.lock()
        inflightHeadPrewarms[itemId]?.cancel()
        inflightHeadPrewarms[itemId] = headPrewarm
        prewarmStartedAtByItem[itemId] = ProcessInfo.processInfo.systemUptime
        prewarmCompletedAtByItem.removeValue(forKey: itemId)
        lock.unlock()

        headPrewarm.start()
    }

    // MARK: - Connection & HTTP Handling

    private func handleConnection(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        lock.lock()
        activeConnections[key] = conn
        lock.unlock()

        // P0：mpv 断开连接（cancelled/failed）时立刻取消对应的上游任务
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                self?.cancelRelay(for: conn)
                self?.lock.lock()
                self?.activeConnections.removeValue(forKey: key)
                if let sid = self?.connSessionIds.removeValue(forKey: key) {
                    self?.sessionActiveConns[sid]?.removeValue(forKey: key)
                }
                self?.lock.unlock()
            default:
                break
            }
        }

        conn.start(queue: queue)
        receiveRequestHeaders(on: conn, buffer: Data())
    }

    private func closeConnection(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        cancelRelay(for: conn)
        lock.lock()
        activeConnections.removeValue(forKey: key)
        if let sid = connSessionIds.removeValue(forKey: key) {
            sessionActiveConns[sid]?.removeValue(forKey: key)
        }
        lock.unlock()
        conn.cancel()
    }

    /// 监听本地客户端（mpv）半关闭 FIN / RST：NWConnection 在对端 close() 时不会把 state 变为 .cancelled，
    /// 只有挂起 receive 才能在毫秒级收到 isComplete == true 或 error，立刻掐断上游 URLSession。
    private func watchClientDisconnect(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, isComplete, error in
            guard let self else { return }
            if isComplete || error != nil {
                self.closeConnection(conn)
            } else if self.isConnectionActive(conn) {
                self.watchClientDisconnect(on: conn)
            }
        }
    }

    private func receiveRequestHeaders(on conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error {
                _ = error
                self.closeConnection(conn)
                return
            }
            var acc = buffer
            if let data { acc.append(data) }
            let delimiter = Data("\r\n\r\n".utf8)
            if let range = acc.range(of: delimiter) {
                let headerData = acc[..<range.lowerBound]
                let headerStr = String(data: headerData, encoding: .utf8) ?? ""
                self.processHttpRequest(headerStr, on: conn)
                return
            }
            if isComplete && acc.isEmpty {
                self.closeConnection(conn)
                return
            }
            if isComplete || acc.count > 65_536 {
                self.sendSimpleResponse(status: "400 Bad Request", on: conn)
                return
            }
            self.receiveRequestHeaders(on: conn, buffer: acc)
        }
    }

    private func processHttpRequest(_ rawHeader: String, on conn: NWConnection) {
        let lines = rawHeader.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendSimpleResponse(status: "400 Bad Request", on: conn)
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendSimpleResponse(status: "400 Bad Request", on: conn)
            return
        }
        let method = String(parts[0]).uppercased()
        let path = String(parts[1])

        // 校验路径格式：/stream/<authToken>/<sessionId>
        let segs = path.split(separator: "/").map(String.init)
        guard segs.count == 3, segs[0] == "stream" else {
            sendSimpleResponse(status: "404 Not Found", on: conn)
            return
        }
        guard segs[1] == authToken else {
            sendSimpleResponse(status: "403 Forbidden", on: conn)
            return
        }
        let sessionId = segs[2]
        let connKey = ObjectIdentifier(conn)
        lock.lock()
        let session = sessions[sessionId]
        if session != nil {
            connSessionIds[connKey] = sessionId
            var cMap = sessionActiveConns[sessionId] ?? [:]
            cMap[connKey] = conn
            sessionActiveConns[sessionId] = cMap
        }
        lock.unlock()
        guard let session else {
            sendSimpleResponse(status: "404 Not Found", on: conn)
            return
        }

        // 请求头已读完，挂上客户端断连监听：mpv 拖动或退出关闭 socket 时立刻中断上游
        watchClientDisconnect(on: conn)

        var rangeHeader: String? = nil
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                if k == "range" {
                    rangeHeader = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
            }
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            if method == "HEAD" {
                await self.handleHead(session: session, on: conn)
            } else if method == "GET" {
                await self.handleGet(session: session, rangeHeader: rangeHeader, on: conn)
            } else {
                self.sendSimpleResponse(status: "405 Method Not Allowed", on: conn)
            }
        }
    }

    private func handleHead(session: SessionConfig, on conn: NWConnection) async {
        let knownTotal = session.knownTotalLength
            ?? rangeCache.totalLength(for: session.cacheKey)
            ?? PlaybackPrewarmer.shared.redirectCache.get(key: session.upstreamURL.absoluteString)?.totalLength
            ?? activeHeadPrewarm(for: session.itemId)?.currentTotalLength()

        var total = knownTotal
        if total == nil, let inflight = activeHeadPrewarm(for: session.itemId) {
            total = await inflight.waitForMetadata(timeoutMs: 3000)
        }

        var resp = "HTTP/1.1 200 OK\r\nAccept-Ranges: bytes\r\nContent-Type: application/octet-stream\r\nConnection: close\r\n"
        if let total, total > 0 {
            resp += "Content-Length: \(total)\r\n"
        }
        resp += "\r\n"
        sendAndClose(Data(resp.utf8), on: conn)
    }

    private func readFromAnyCache(cacheKey: String, offset: Int64, maxLength: Int) -> Data? {
        if let d = rangeCache.read(cacheKey: cacheKey, offset: offset, maxLength: maxLength), !d.isEmpty {
            return d
        }
        return nil
    }

    private func handleGet(session: SessionConfig, rangeHeader: String?, on conn: NWConnection) async {
        let reqStartTime = ProcessInfo.processInfo.systemUptime
        let sessShort = String(session.sessionId.prefix(6))
        let parsedRange = Self.parseByteRange(rangeHeader)
        // 不带 Range 的请求一律当作 bytes=0- 处理（不返回截断的 200）
        let reqStart: Int64 = parsedRange?.start ?? 0
        let reqEnd: Int64? = parsedRange?.end
        let rangeLabel = reqEnd.map { "bytes=\(reqStart)-\($0)" } ?? "bytes=\(reqStart)-"
        // 新 Range 到达时清理回压挂起或距离过远的旧上游连接
        cancelDistantOrSuspendedRelays(forSession: session.sessionId, newStart: reqStart)
        // 若 mpv 已跳离文件头（如续播/拖动），立即取消未完成的头部预热，避免与续播/拖动抢连接和带宽
        if reqStart > 4 * 1024 * 1024 {
            lock.lock()
            let staleHead = inflightHeadPrewarms.removeValue(forKey: session.itemId)
            lock.unlock()
            staleHead?.cancel()
        }

        // 1) 如果未启用磁盘大缓存且请求头部（reqStart == 0），接管进行中的头部预热下载流
        if session.diskCache == nil,
           reqStart == 0,
           readFromAnyCache(cacheKey: session.cacheKey, offset: 0, maxLength: 1) == nil,
           let inflight = activeHeadPrewarm(for: session.itemId), inflight.matches(session) {
            let snap = inflight.snapshotState()
            if !snap.failed && (!snap.finished || snap.bytesReceived > 0) {
                var resolvedTotal = session.knownTotalLength
                    ?? rangeCache.totalLength(for: session.cacheKey)
                    ?? PlaybackPrewarmer.shared.redirectCache.get(key: session.upstreamURL.absoluteString)?.totalLength
                if resolvedTotal == nil {
                    resolvedTotal = await inflight.waitForMetadata(timeoutMs: PlaybackStartupPolicy.upstreamTimeoutMs)
                }
                if let total = resolvedTotal, total > 0 {
                    let targetEnd = min(reqEnd ?? (total - 1), total - 1)
                    if targetEnd >= 0 {
                        let totalToSend = targetEnd + 1
                        let header = "HTTP/1.1 206 Partial Content\r\n"
                            + "Accept-Ranges: bytes\r\n"
                            + "Content-Type: application/octet-stream\r\n"
                            + "Content-Range: bytes 0-\(targetEnd)/\(total)\r\n"
                            + "Content-Length: \(totalToSend)\r\n"
                            + "Connection: close\r\n\r\n"
                        guard await sendChunk(Data(header.utf8), on: conn) else {
                            closeConnection(conn)
                            return
                        }
                        let tail = min(totalToSend, inflight.headEndInclusive + 1)
                        // 优先拿到头部首块，避免与冷回源抢带宽。余下头部和续段握手并行。
                        let first = await inflight.readChunk(from: 0, maxLength: Int(min(tail, 256 * 1024)))
                        let prefix = Task<Int64, Never> { [self] in
                            var cursor: Int64 = 0
                            var firstByteMs = -1
                            while cursor < tail {
                                let want = Int(min(Int64(256 * 1024), tail - cursor))
                                let data: Data?
                                if cursor == 0 { data = first }
                                else { data = await inflight.readChunk(from: Int(cursor), maxLength: want) }
                                guard let chunk = data, !chunk.isEmpty else { break }
                                guard isConnectionActive(conn), await sendChunk(chunk, on: conn) else { return -1 }
                                session.diskCache?.write(offset: cursor, data: chunk)
                                if firstByteMs < 0 {
                                    firstByteMs = max(0, Int(((ProcessInfo.processInfo.systemUptime - reqStartTime) * 1000).rounded()))
                                    recordFirstByteSuccess(session: session)
                                }
                                cursor += Int64(chunk.count)
                            }
                            emitProxyReq("[E2E] PROXYREQ sess=\(sessShort) range=\(rangeLabel) src=inflight_prewarm upStatus=206 sentBytes=\(cursor) firstByteMs=\(firstByteMs)")
                            return cursor
                        }
                        if tail == totalToSend || first == nil {
                            let delivered = await prefix.value
                            guard delivered >= 0, delivered < totalToSend else {
                                closeConnection(conn)
                                return
                            }
                            await streamWithHttp11Direct(
                                session: session, reqStart: delivered, reqEnd: reqEnd, hasRangeHeader: true,
                                sendResponseHeaders: false, reqStartTime: ProcessInfo.processInfo.systemUptime,
                                rangeLabel: "bytes=\(delivered)-", on: conn
                            )
                        } else {
                            await streamWithHttp11Direct(
                                session: session, reqStart: tail, reqEnd: reqEnd, hasRangeHeader: true,
                                sendResponseHeaders: false, reqStartTime: ProcessInfo.processInfo.systemUptime,
                                rangeLabel: "bytes=\(tail)-", prefix: prefix, on: conn
                            )
                        }
                        return
                    }
                }
            }
        }

        let knownTotal = session.knownTotalLength
            ?? rangeCache.totalLength(for: session.cacheKey)
            ?? PlaybackPrewarmer.shared.redirectCache.get(key: session.upstreamURL.absoluteString)?.totalLength
            ?? activeHeadPrewarm(for: session.itemId)?.currentTotalLength()

        // total 未知时不走缓存，直接走原生 HTTP/1.1 上游
        guard let total = knownTotal, total > 0, reqStart < total else {
            emitOpenTrace("[E2E] OPENTRACE proxy hit=0 start=\(reqStart) len=0")
            await streamWithHttp11Direct(
                session: session,
                reqStart: reqStart,
                reqEnd: reqEnd,
                hasRangeHeader: parsedRange != nil,
                sendResponseHeaders: true,
                reqStartTime: reqStartTime,
                rangeLabel: rangeLabel,
                on: conn
            )
            return
        }

        let targetEnd: Int64 = min(reqEnd ?? (total - 1), total - 1)
        guard targetEnd >= reqStart else {
            sendSimpleResponse(status: "416 Range Not Satisfiable", on: conn)
            return
        }
        let totalToSend: Int64 = targetEnd - reqStart + 1

        // 2) 单流“上游 → 磁盘缓存 → 下游”解耦模式（开启“最大缓存”时启用，永远只有 1 条上游 TCP 连接，0 并发抢速！）
        let isTailIndexProbe = (total - reqStart) <= 4 * 1024 * 1024
        if let diskCache = session.diskCache, let diskProducer = session.diskProducer {
            // 若为文件尾小索引探测（如 MKV Cues），命中磁盘则秒回，未命中则走短连接透传并落盘，绝不打断正片主预拉流
            if isTailIndexProbe {
                let diskEnd = diskCache.contiguousCachedEnd(from: reqStart)
                if diskEnd > reqStart {
                    let clampedEnd = min(diskEnd - 1, targetEnd)
                    let header = "HTTP/1.1 206 Partial Content\r\n"
                        + "Accept-Ranges: bytes\r\n"
                        + "Content-Type: application/octet-stream\r\n"
                        + "Content-Range: bytes \(reqStart)-\(targetEnd)/\(total)\r\n"
                        + "Content-Length: \(totalToSend)\r\n"
                        + "Connection: close\r\n\r\n"
                    if await sendChunk(Data(header.utf8), on: conn) {
                        var cursor = reqStart
                        while cursor <= clampedEnd {
                            let want = Int(min(Int64(262_144), clampedEnd - cursor + 1))
                            guard let chunk = diskCache.read(offset: cursor, maxLength: want), !chunk.isEmpty else { break }
                            guard isConnectionActive(conn), await sendChunk(chunk, on: conn) else {
                                closeConnection(conn)
                                return
                            }
                            cursor += Int64(chunk.count)
                        }
                        if cursor > targetEnd {
                            closeConnection(conn)
                            return
                        }
                        let tailLabel = reqEnd.map { "bytes=\(cursor)-\($0)" } ?? "bytes=\(cursor)-"
                        await streamWithHttp11Direct(
                            session: session, reqStart: cursor, reqEnd: reqEnd, hasRangeHeader: true,
                            sendResponseHeaders: false, reqStartTime: ProcessInfo.processInfo.systemUptime,
                            rangeLabel: tailLabel, on: conn
                        )
                        return
                    }
                    closeConnection(conn)
                    return
                }
            } else {
                // 正片主请求：先将已有头部预热缓存（如 0..1.5MB）顺手写入磁盘缓存，避免重下头部
                if reqStart < 2 * 1024 * 1024 {
                    var warmCursor: Int64 = reqStart
                    while warmCursor < min(total, 2 * 1024 * 1024) {
                        guard let cached = readFromAnyCache(cacheKey: session.cacheKey, offset: warmCursor, maxLength: 512 * 1024),
                              !cached.isEmpty else { break }
                        diskCache.write(offset: warmCursor, data: cached)
                        warmCursor += Int64(cached.count)
                    }
                }
                // 启动/复用唯一上游单流生产者
                diskProducer.ensureStreaming(from: reqStart)

                let header = "HTTP/1.1 206 Partial Content\r\n"
                    + "Accept-Ranges: bytes\r\n"
                    + "Content-Type: application/octet-stream\r\n"
                    + "Content-Range: bytes \(reqStart)-\(targetEnd)/\(total)\r\n"
                    + "Content-Length: \(totalToSend)\r\n"
                    + "Connection: close\r\n\r\n"
                guard await sendChunk(Data(header.utf8), on: conn) else {
                    closeConnection(conn)
                    return
                }

                var cursor = reqStart
                var firstByteSent = false
                while cursor <= targetEnd && isConnectionActive(conn) && isSessionActive(session.sessionId) {
                    let want = Int(min(Int64(262_144), targetEnd - cursor + 1))
                    if let chunk = diskCache.read(offset: cursor, maxLength: want), !chunk.isEmpty {
                        guard await sendChunk(chunk, on: conn) else {
                            closeConnection(conn)
                            return
                        }
                        if !firstByteSent {
                            firstByteSent = true
                            recordFirstByteSuccess(session: session, reqStart: reqStart)
                        }
                        cursor += Int64(chunk.count)
                        continue
                    }
                    // 磁盘已满用户上限（如 1GB）且播放进度已超出已落盘范围：无缝切单流直连续传
                    if diskCache.isFull() {
                        let tailLabel = reqEnd.map { "bytes=\(cursor)-\($0)" } ?? "bytes=\(cursor)-"
                        await streamWithHttp11Direct(
                            session: session, reqStart: cursor, reqEnd: reqEnd, hasRangeHeader: true,
                            sendResponseHeaders: false, reqStartTime: ProcessInfo.processInfo.systemUptime,
                            rangeLabel: tailLabel, on: conn
                        )
                        return
                    }
                    if diskCache.isProducerEndedOrClosed() {
                        // 若因前向 90s 休眠退出但播放器已追到此处，立刻推进窗口并唤醒续拉
                        if isSessionActive(session.sessionId) && isConnectionActive(conn) && !diskCache.isFull() {
                            diskProducer.ensureStreaming(from: cursor, forceAdvanceWindow: true)
                            if !diskCache.isProducerEndedOrClosed() {
                                await diskCache.waitForNewData(at: cursor)
                                continue
                            }
                        }
                        break
                    }
                    diskProducer.ensureStreaming(from: cursor, forceAdvanceWindow: true)
                    await diskCache.waitForNewData(at: cursor)
                }
                closeConnection(conn)
                return
            }
        }

        // 续播前的非零区间探测：只取已完整到达的区间，不为文件中段等待头部下载。
        let readyHead = reqStart > 0 && reqEnd != nil && totalToSend <= 1536 * 1024
            ? activeHeadPrewarm(for: session.itemId)?.readyRange(
                session: session, start: reqStart, end: targetEnd, total: total
            ) : nil
        let resumeBytes = reqStart > 0 ? lock.withLock { resumeWarm }?.resumeBytes(
            session: session, start: reqStart, end: targetEnd, total: total
        ) : nil
        let probeMax = Int(min(totalToSend, Int64(2 * 1024 * 1024)))
        if let firstChunk = resumeBytes ?? readyHead ?? session.indexCache?.read(start: reqStart, end: targetEnd, total: total) ?? readFromAnyCache(cacheKey: session.cacheKey, offset: reqStart, maxLength: probeMax),
           !firstChunk.isEmpty {
            var cachedChunks: [Data] = []
            var cursor = reqStart
            var chunkToCollect: Data? = firstChunk
            let maxCollectBytes: Int64 = 4 * 1024 * 1024
            while let data = chunkToCollect, !data.isEmpty, cursor <= targetEnd {
                let remaining = targetEnd - cursor + 1
                let slice = Int64(data.count) > remaining ? data.prefix(Int(remaining)) : data
                cachedChunks.append(slice)
                cursor += Int64(slice.count)
                if cursor > targetEnd || (cursor - reqStart) >= maxCollectBytes {
                    break
                }
                let nextMax = Int(min(targetEnd - cursor + 1, Int64(2 * 1024 * 1024)))
                chunkToCollect = readFromAnyCache(cacheKey: session.cacheKey, offset: cursor, maxLength: nextMax)
            }
            let totalCachedBytes = Int(cursor - reqStart)
            let zone: String = reqStart == 0 ? "head" : ((total - reqStart) <= 4 * 1024 * 1024 ? "tail" : "mid")
            emitOpenTrace("[E2E] OPENTRACE proxy hit=1 start=\(reqStart) len=\(totalCachedBytes) zone=\(zone)")

            let tailStart = cursor
            let needsUpstreamTail = (tailStart <= targetEnd)
            let header = "HTTP/1.1 206 Partial Content\r\n"
                + "Accept-Ranges: bytes\r\n"
                + "Content-Type: application/octet-stream\r\n"
                + "Content-Range: bytes \(reqStart)-\(targetEnd)/\(total)\r\n"
                + "Content-Length: \(totalToSend)\r\n"
                + "Connection: close\r\n\r\n"

            guard await sendChunk(Data(header.utf8), on: conn) else {
                closeConnection(conn)
                return
            }

            let prefix = Task<Int64, Never> { [self, cachedChunks] in
                var sent: Int64 = 0
                var firstByteMs = -1
                for slice in cachedChunks {
                    guard isConnectionActive(conn), await sendChunk(slice, on: conn) else { return -1 }
                    session.diskCache?.write(offset: reqStart + sent, data: slice)
                    if firstByteMs < 0 {
                        firstByteMs = max(0, Int(((ProcessInfo.processInfo.systemUptime - reqStartTime) * 1000).rounded()))
                        recordFirstByteSuccess(session: session, reqStart: reqStart)
                    }
                    sent += Int64(slice.count)
                }
                emitProxyReq("[E2E] PROXYREQ sess=\(sessShort) range=\(rangeLabel) src=cache upStatus=206 sentBytes=\(sent) firstByteMs=\(firstByteMs)")
                return reqStart + sent
            }
            if !needsUpstreamTail {
                _ = await prefix.value
                closeConnection(conn)
                return
            }
            let tailRangeLabel = reqEnd.map { "bytes=\(tailStart)-\($0)" } ?? "bytes=\(tailStart)-"
            await streamWithHttp11Direct(
                session: session,
                reqStart: tailStart,
                reqEnd: reqEnd,
                hasRangeHeader: true,
                sendResponseHeaders: false,
                reqStartTime: ProcessInfo.processInfo.systemUptime,
                rangeLabel: tailRangeLabel,
                prefix: prefix,
                on: conn
            )
            return
        }

        // 3) 缓存未命中：直接走原生 HTTP/1.1 连续长流（与 SenPlayer / mpv 直连同协议栈）
        let missZone: String = reqStart == 0 ? "head" : ((total - reqStart) <= 4 * 1024 * 1024 ? "tail" : "mid")
        emitOpenTrace("[E2E] OPENTRACE proxy hit=0 start=\(reqStart) len=0 zone=\(missZone)")
        await streamWithHttp11Direct(
            session: session,
            reqStart: reqStart,
            reqEnd: reqEnd,
            hasRangeHeader: parsedRange != nil,
            sendResponseHeaders: true,
            reqStartTime: reqStartTime,
            rangeLabel: rangeLabel,
            on: conn
        )
    }

    /// 原生 NWConnection HTTP/1.1 单流双缓冲透传（强制 TLS ALPN http/1.1，绕开 URLSession HTTP/2 流控窗口限速；建连/协议异常时无缝回退 URLSession 兜底）。
    private func streamWithHttp11Direct(
        session: SessionConfig,
        reqStart: Int64,
        reqEnd: Int64?,
        hasRangeHeader: Bool,
        sendResponseHeaders: Bool,
        reqStartTime: TimeInterval,
        rangeLabel: String,
        prefix: Task<Int64, Never>? = nil,
        on conn: NWConnection
    ) async {
        let sessShort = String(session.sessionId.prefix(6))
        let itemId = session.itemId
        let streamer = Http11DirectStreamRelay(
            queue: queue,
            session: session,
            reqStart: reqStart,
            reqEnd: reqEnd,
            hasRangeHeader: hasRangeHeader,
            onBytesRead: { [weak self] n in
                self?.addUpstreamBytes(n, itemId: itemId)
            },
            onSessionURLUpdated: { [weak self] newURL in
                guard let self else { return }
                self.lock.lock()
                self.sessions[session.sessionId]?.upstreamURL = newURL
                self.lock.unlock()
            },
            isActive: { [weak self] in
                guard let self else { return false }
                return !Task.isCancelled && self.isSessionActive(session.sessionId) && self.isConnectionActive(conn)
            }
        )
        bindStreamer(streamer, sessionId: session.sessionId, conn: conn, startOffset: reqStart)
        defer {
            unbindStreamer(streamer, sessionId: session.sessionId, conn: conn)
            streamer.cancel()
        }

        let outcome = await streamer.run(
            downstream: conn,
            prefix: prefix,
            sendResponseHeaders: sendResponseHeaders,
            onFirstByte: { [weak self] in
                self?.recordFirstByteSuccess(session: session, reqStart: reqStart, isNewUpstream: true)
            }
        )

        if let prefix {
            let delivered = await prefix.value
            guard delivered >= 0, !streamer.isCancelled, isSessionActive(session.sessionId), isConnectionActive(conn) else {
                closeConnection(conn)
                return
            }
            if delivered < reqStart {
                // 原预读提前结束，丢弃错位的续段，从实际已写入的偏移接续。
                streamer.cancel()
                unbindStreamer(streamer, sessionId: session.sessionId, conn: conn)
                await streamWithHttp11Direct(
                    session: session, reqStart: delivered, reqEnd: reqEnd, hasRangeHeader: true,
                    sendResponseHeaders: false, reqStartTime: ProcessInfo.processInfo.systemUptime,
                    rangeLabel: "bytes=\(delivered)-", on: conn
                )
                return
            }
        }
        if outcome.fallbackURLSession && outcome.sentBytes == 0 && !streamer.isCancelled && isSessionActive(session.sessionId) && isConnectionActive(conn) {
            await streamFromUpstream(
                session: session,
                reqStart: reqStart,
                reqEnd: reqEnd,
                hasRangeHeader: hasRangeHeader,
                sendResponseHeaders: sendResponseHeaders,
                reqStartTime: reqStartTime,
                rangeLabel: rangeLabel,
                on: conn
            )
            return
        }

        if outcome.timedOut && outcome.sentBytes == 0 && !streamer.isCancelled {
            recordFirstByteTimeout(session: session)
        }
        let firstByteMs = outcome.firstByteUptime.map { max(0, Int((($0 - reqStartTime) * 1000.0).rounded())) } ?? -1
        emitProxyReq("[E2E] PROXYREQ sess=\(sessShort) range=\(rangeLabel) src=http11_nw upStatus=\(outcome.lastStatus) sentBytes=\(outcome.sentBytes) firstByteMs=\(firstByteMs)")
        closeConnection(conn)
    }

    private func streamFromUpstream(
        session: SessionConfig,
        reqStart: Int64,
        reqEnd: Int64?,
        hasRangeHeader: Bool,
        sendResponseHeaders: Bool,
        reqStartTime: TimeInterval,
        rangeLabel: String,
        on conn: NWConnection
    ) async {
        let sessShort = String(session.sessionId.prefix(6))
        var currentUpstream = session.upstreamURL
        var didRefreshAuth = false
        var attempt = 0
        let maxAttempts = 2
        // R1：严格对齐安卓 LocalStreamProxy.kt DEFAULT_UPSTREAM_HEADER_TIMEOUT_MS = 6500ms
        let firstByteTimeoutSec = PlaybackStartupPolicy.upstreamTimeout

        while attempt < maxAttempts {
            // 若会话已注销或客户端已断开，立即终止，绝不再发起新的上游连接
            guard !Task.isCancelled, isSessionActive(session.sessionId), isConnectionActive(conn) else {
                closeConnection(conn)
                return
            }
            attempt += 1
            let effectiveURL = PlaybackPrewarmer.shared.redirectCache.get(key: currentUpstream.absoluteString)?.finalURL ?? currentUpstream
            var req = URLRequest(url: effectiveURL)
            req.httpMethod = "GET"
            req.timeoutInterval = 60.0
            req.assumesHTTP3Capable = false
            if hasRangeHeader {
                let rangeVal = reqEnd.map { "bytes=\(reqStart)-\($0)" } ?? "bytes=\(reqStart)-"
                req.setValue(rangeVal, forHTTPHeaderField: "Range")
            }
            for (k, v) in session.headers {
                req.setValue(v, forHTTPHeaderField: k)
            }

            let itemId = session.itemId
            let relay = UpstreamChunkRelay(onBytesRead: { [weak self] n in
                self?.addUpstreamBytes(n, itemId: itemId)
            })
            // 握手前即绑定到 session 与 conn：退出/拖拽/客户端断开时即使还在等待首字节也能立刻取消
            bindPendingRelay(relay, sessionId: session.sessionId, conn: conn, startOffset: reqStart)
            let queuedMs = max(0, Int(((ProcessInfo.processInfo.systemUptime - reqStartTime) * 1000.0).rounded()))
            let suspendedSnap = suspendedRelayCount()
            do {
                // 首字节超时竞速（防止上游挂起卡死 mpv 拖动）
                let started: (HTTPURLResponse, URLSessionDataTask)? = await withTaskGroup(of: (HTTPURLResponse, URLSessionDataTask)?.self) { group in
                    group.addTask {
                        try? await relay.start(request: req, session: self.upstreamSession)
                    }
                    group.addTask {
                        try? await Task.sleep(nanoseconds: UInt64(firstByteTimeoutSec * 1_000_000_000))
                        return nil
                    }
                    let first = await group.next() ?? nil
                    group.cancelAll()
                    return first
                }

                guard let (http, dataTask) = started else {
                    let wasCancelled = relay.isCancelled || Task.isCancelled || !isSessionActive(session.sessionId) || !isConnectionActive(conn)
                    unbindRelay(relay, task: nil, sessionId: session.sessionId, conn: conn)
                    relay.cancelActiveTask()
                    if !wasCancelled {
                        let elapsedMs = max(0, Int(((ProcessInfo.processInfo.systemUptime - reqStartTime) * 1000.0).rounded()))
                        emitProxyReq("[E2E] PROXYREQ sess=\(sessShort) range=\(rangeLabel) src=wait timeout upStatus=0 sentBytes=0 firstByteMs=\(elapsedMs) queuedMs=\(queuedMs) suspendedTasks=\(suspendedSnap)")
                        recordFirstByteTimeout(session: session)
                    }
                    closeConnection(conn)
                    return
                }

                if relay.isCancelled || Task.isCancelled || !isSessionActive(session.sessionId) || !isConnectionActive(conn) {
                    unbindRelay(relay, task: dataTask, sessionId: session.sessionId, conn: conn)
                    relay.cancelActiveTask()
                    closeConnection(conn)
                    return
                }

                bindRelay(relay, task: dataTask, sessionId: session.sessionId, conn: conn, startOffset: reqStart)
                defer {
                    unbindRelay(relay, task: dataTask, sessionId: session.sessionId, conn: conn)
                    relay.cancelActiveTask()
                }

                // 401/403/410：清 302 缓存并调用回调换新 PlaybackInfo
                if [401, 403, 410].contains(http.statusCode) {
                    dataTask.cancel()
                    PlaybackPrewarmer.shared.redirectCache.invalidate(key: currentUpstream.absoluteString)
                    if !didRefreshAuth, let refresh = session.refreshCallback, let newURL = await refresh() {
                        didRefreshAuth = true
                        currentUpstream = newURL
                        lock.lock()
                        sessions[session.sessionId]?.upstreamURL = newURL
                        lock.unlock()
                        continue
                    }
                    if sendResponseHeaders {
                        sendSimpleResponse(status: "\(http.statusCode) Upstream Error", on: conn)
                    } else {
                        closeConnection(conn)
                    }
                    return
                }

                // 429/502/503/504：短暂等待后重试一次
                if [429, 502, 503, 504].contains(http.statusCode), attempt < maxAttempts {
                    dataTask.cancel()
                    let retryAfterSec = min(2.0, max(0.25, Double(http.value(forHTTPHeaderField: "Retry-After") ?? "0.25") ?? 0.25))
                    try? await Task.sleep(nanoseconds: UInt64(retryAfterSec * 1_000_000_000))
                    continue
                }

                guard (200...299).contains(http.statusCode) else {
                    dataTask.cancel()
                    if http.statusCode == 404 {
                        PlaybackPrewarmer.shared.redirectCache.invalidate(key: currentUpstream.absoluteString)
                    }
                    if sendResponseHeaders {
                        sendSimpleResponse(status: "\(http.statusCode) Upstream Error", on: conn)
                    } else {
                        closeConnection(conn)
                    }
                    return
                }

                // 缓存拼接续传时上游必须返回 206，若上游忽略 Range 返回 200 则直接断开避免字节错位
                if !sendResponseHeaders && http.statusCode != 206 {
                    dataTask.cancel()
                    closeConnection(conn)
                    return
                }

                // 更新 302 最终直链缓存
                let totalLen = PlaybackPrewarmer.parseTotalLength(from: http)
                let etag = http.value(forHTTPHeaderField: "ETag")
                let lastMod = http.value(forHTTPHeaderField: "Last-Modified")
                if let finalURL = http.url {
                    PlaybackPrewarmer.shared.redirectCache.put(
                        key: currentUpstream.absoluteString,
                        entry: PrewarmedRedirectEntry(
                            finalURL: finalURL,
                            totalLength: totalLen,
                            etag: etag,
                            lastModified: lastMod,
                            cachedAt: Date()
                        )
                    )
                }

                // 仅当尚未发送响应头时才把 HTTP 响应头回给 mpv（缓存拼接续传时头已在前面发过）
                if sendResponseHeaders {
                    let statusText = http.statusCode == 206 ? "206 Partial Content" : "200 OK"
                    var header = "HTTP/1.1 \(statusText)\r\nAccept-Ranges: bytes\r\n"
                    if let ct = http.value(forHTTPHeaderField: "Content-Type") {
                        header += "Content-Type: \(ct)\r\n"
                    } else {
                        header += "Content-Type: application/octet-stream\r\n"
                    }
                    if let cr = http.value(forHTTPHeaderField: "Content-Range") {
                        header += "Content-Range: \(cr)\r\n"
                    }
                    if let cl = http.value(forHTTPHeaderField: "Content-Length") {
                        header += "Content-Length: \(cl)\r\n"
                    }
                    header += "Connection: close\r\n\r\n"

                    guard await sendChunk(Data(header.utf8), on: conn) else {
                        closeConnection(conn)
                        return
                    }
                }

                // 零盘写流水线透传热循环：直接由 UpstreamChunkRelay 批量合并并多批次在途写入 NWConnection，消除每 16KB 一次的 async/await 停等
                let pipeResult = try await relay.pipe(to: conn) { [weak self] in
                    self?.recordFirstByteSuccess(session: session, reqStart: reqStart, isNewUpstream: true)
                }
                let sentBytes = pipeResult.sentBytes
                let firstByteMs: Int
                if let fbUptime = pipeResult.firstByteUptime {
                    firstByteMs = max(0, Int(((fbUptime - reqStartTime) * 1000.0).rounded()))
                } else {
                    firstByteMs = -1
                }

                emitProxyReq("[E2E] PROXYREQ sess=\(sessShort) range=\(rangeLabel) src=upstream upStatus=\(http.statusCode) sentBytes=\(sentBytes) firstByteMs=\(firstByteMs) queuedMs=\(queuedMs) suspendedTasks=\(suspendedSnap)")
                closeConnection(conn)
                return
            } catch {
                // 主动取消（退出播放、拖动进度条、mpv 断开连接）绝不重试、绝不作废 302 缓存，彻底杜绝旧流复活
                if relay.isCancelled
                    || Task.isCancelled
                    || !isSessionActive(session.sessionId)
                    || !isConnectionActive(conn)
                    || (error as? URLError)?.code == .cancelled {
                    unbindRelay(relay, task: nil, sessionId: session.sessionId, conn: conn)
                    relay.cancelActiveTask()
                    closeConnection(conn)
                    return
                }
                PlaybackPrewarmer.shared.redirectCache.invalidate(key: currentUpstream.absoluteString)
                if attempt < maxAttempts {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    continue
                }
                emitProxyReq("[E2E] PROXYREQ sess=\(sessShort) range=\(rangeLabel) src=upstream err=\(error.localizedDescription)")
                closeConnection(conn)
                return
            }
        }
        closeConnection(conn)
    }

    private func sendChunk(_ data: Data, on conn: NWConnection) async -> Bool {
        await withCheckedContinuation { cont in
            conn.send(content: data, completion: .contentProcessed { err in
                cont.resume(returning: err == nil)
            })
        }
    }

    private func sendAndClose(_ data: Data, on conn: NWConnection) {
        conn.send(content: data, completion: .contentProcessed { [weak self] _ in
            self?.closeConnection(conn)
        })
    }

    private func sendSimpleResponse(status: String, on conn: NWConnection) {
        PlaybackErrorReporter.shared.recordProxyReq("PROXYREQ simpleStatus=\(status)")
        let resp = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        sendAndClose(Data(resp.utf8), on: conn)
    }

    static func parseByteRange(_ header: String?) -> (start: Int64, end: Int64?)? {
        guard let header = header?.trimmingCharacters(in: .whitespacesAndNewlines),
              header.lowercased().hasPrefix("bytes=") else {
            return nil
        }
        let spec = String(header.dropFirst("bytes=".count)).split(separator: ",").first.map(String.init) ?? ""
        let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return nil }
        guard let start = Int64(bounds[0].trimmingCharacters(in: .whitespaces)), start >= 0 else {
            return nil
        }
        let endPart = bounds[1].trimmingCharacters(in: .whitespaces)
        if endPart.isEmpty {
            return (start, nil)
        }
        guard let end = Int64(endPart), end >= start else { return nil }
        return (start, end)
    }
}

/// R1：带硬背压的独立 URLSessionDataDelegate 流水线转发器（每条流独立 URLSession，避免共享 HTTP/2 连接上 dataTask.suspend() 造成队头阻塞卡死；直接多批次流水线写入 NWConnection，消除每 16KB 一次的 async/await 停等）。
private final class UpstreamChunkRelay: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct PipeResult {
        let sentBytes: Int64
        let firstByteUptime: TimeInterval?
    }

    private static let highWaterBytes = 12 * 1024 * 1024
    private static let lowWaterBytes = 4 * 1024 * 1024
    private static let maxCoalesceBytes = 512 * 1024
    private static let maxInFlightSends = 4
    private static let maxInFlightBytes = 2 * 1024 * 1024
    private static let bytesReportBatchThreshold: Int64 = 1 * 1024 * 1024

    private let lock = NSLock()
    private let onBytesRead: (@Sendable (Int64) -> Void)?
    private var responseContinuation: CheckedContinuation<(HTTPURLResponse, URLSessionDataTask), Error>?
    private var pipeConn: NWConnection?
    private var pipeCompletion: CheckedContinuation<PipeResult, Error>?
    private var pipeOnFirstByte: (@Sendable () -> Void)?
    private var bufferQueue: [Data] = []
    private var queueHead: Int = 0
    private var bufferedBytes: Int = 0
    private var inFlightSends: Int = 0
    private var inFlightBytes: Int = 0
    private var totalSentBytes: Int64 = 0
    private var firstByteUptime: TimeInterval? = nil
    private var didNotifyFirstByte: Bool = false
    private var writeFailed: Bool = false
    private var isDraining: Bool = false
    private var pendingReportedBytes: Int64 = 0
    private var isSuspended: Bool = false
    private var suspendTimeoutItem: DispatchWorkItem? = nil
    private var completed: Bool = false
    private var completionError: Error? = nil
    private var cancelled: Bool = false
    private var task: URLSessionDataTask?
    private var delegateSession: URLSession?

    var isCurrentlySuspended: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isSuspended && !cancelled && !completed
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    init(onBytesRead: (@Sendable (Int64) -> Void)? = nil) {
        self.onBytesRead = onBytesRead
        super.init()
    }

    func cancelActiveTask() {
        lock.lock()
        cancelled = true
        completed = true
        bufferQueue.removeAll()
        queueHead = 0
        bufferedBytes = 0
        let wasSuspended = isSuspended
        isSuspended = false
        let timeoutItem = suspendTimeoutItem
        suspendTimeoutItem = nil
        let t = task
        task = nil
        let s = delegateSession
        delegateSession = nil
        let respCont = responseContinuation
        responseContinuation = nil
        let finishPipe = finishPipeLocked()
        let flushedBytes = pendingReportedBytes
        pendingReportedBytes = 0
        lock.unlock()

        if flushedBytes > 0 {
            onBytesRead?(flushedBytes)
        }
        timeoutItem?.cancel()
        if wasSuspended {
            t?.resume()
        }
        t?.cancel()
        s?.invalidateAndCancel()
        respCont?.resume(throwing: URLError(.cancelled))
        finishPipe?()
    }

    func start(
        request: URLRequest,
        session: URLSession
    ) async throws -> (HTTPURLResponse, URLSessionDataTask) {
        let cfg = session.configuration
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        lock.lock()
        if cancelled {
            lock.unlock()
            s.invalidateAndCancel()
            throw URLError(.cancelled)
        }
        self.delegateSession = s
        lock.unlock()

        return try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if cancelled {
                lock.unlock()
                s.invalidateAndCancel()
                cont.resume(throwing: URLError(.cancelled))
                return
            }
            self.responseContinuation = cont
            let t = s.dataTask(with: request)
            self.task = t
            lock.unlock()
            t.resume()
        }
    }

    /// 将上游数据直接通过多批次流水线写入 NWConnection，直到上游 EOF、客户端断连或取消。
    func pipe(to conn: NWConnection, onFirstByte: (@Sendable () -> Void)? = nil) async throws -> PipeResult {
        return try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if cancelled || writeFailed {
                let res = PipeResult(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime)
                lock.unlock()
                cont.resume(returning: res)
                return
            }
            if completed && queueHead >= bufferQueue.count && inFlightSends == 0 {
                let err = completionError
                let res = PipeResult(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime)
                lock.unlock()
                if let err, res.sentBytes == 0 {
                    cont.resume(throwing: err)
                } else {
                    cont.resume(returning: res)
                }
                return
            }
            self.pipeConn = conn
            self.pipeCompletion = cont
            self.pipeOnFirstByte = onFirstByte
            lock.unlock()

            drainPipe()
        }
    }

    /// 必须在持有 `lock` 时调用；取出并合并最多 `maxCoalesceBytes` 数据块。
    private func dequeueCoalescedLocked() -> Data {
        let first = bufferQueue[queueHead]
        queueHead += 1
        var drainedBytes = first.count
        var result: Data
        if queueHead < bufferQueue.count && drainedBytes < Self.maxCoalesceBytes {
            var extraCount = 0
            var scan = queueHead
            var targetTotal = drainedBytes
            while scan < bufferQueue.count && (targetTotal + bufferQueue[scan].count) <= Self.maxCoalesceBytes {
                targetTotal += bufferQueue[scan].count
                extraCount += 1
                scan += 1
            }
            if extraCount > 0 {
                result = Data(capacity: targetTotal)
                result.append(first)
                for _ in 0..<extraCount {
                    result.append(bufferQueue[queueHead])
                    queueHead += 1
                }
                drainedBytes = targetTotal
            } else {
                result = first
            }
        } else {
            result = first
        }
        if queueHead >= bufferQueue.count {
            bufferQueue.removeAll(keepingCapacity: true)
            queueHead = 0
        } else if queueHead >= 64 {
            bufferQueue.removeFirst(queueHead)
            queueHead = 0
        }
        bufferedBytes = max(0, bufferedBytes - drainedBytes)
        return result
    }

    /// 必须在持有 `lock` 时调用；水位回落到 lowWaterBytes 以下时恢复上游拉流。
    private func checkResumeLocked() -> (URLSessionDataTask?, DispatchWorkItem?) {
        let totalPending = bufferedBytes + inFlightBytes
        if isSuspended && totalPending <= Self.lowWaterBytes && !cancelled && !completed {
            isSuspended = false
            let t = task
            let timeout = suspendTimeoutItem
            suspendTimeoutItem = nil
            return (t, timeout)
        }
        return (nil, nil)
    }

    /// 必须在持有 `lock` 时调用；取出一次性 pipe 完成回调，保证 continuation 最多 resume 一次。
    private func finishPipeLocked() -> (() -> Void)? {
        guard let cont = pipeCompletion else { return nil }
        pipeCompletion = nil
        pipeConn = nil
        pipeOnFirstByte = nil
        let err = completionError
        let res = PipeResult(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime)
        let shouldThrow = (err != nil && !cancelled && !writeFailed && res.sentBytes == 0)
        return {
            if shouldThrow, let err {
                cont.resume(throwing: err)
            } else {
                cont.resume(returning: res)
            }
        }
    }

    /// 单一 drainer 串行向 NWConnection 提交最多 `maxInFlightSends` / `maxInFlightBytes` 个并发写批次，100% 保序且零停等。
    private func drainPipe() {
        lock.lock()
        if isDraining {
            lock.unlock()
            return
        }
        isDraining = true
        while true {
            guard let conn = pipeConn else {
                isDraining = false
                lock.unlock()
                return
            }
            if cancelled || writeFailed {
                let finish = finishPipeLocked()
                isDraining = false
                lock.unlock()
                finish?()
                return
            }
            if queueHead < bufferQueue.count && inFlightSends < Self.maxInFlightSends && inFlightBytes < Self.maxInFlightBytes {
                let batch = dequeueCoalescedLocked()
                let batchLen = batch.count
                inFlightSends += 1
                inFlightBytes += batchLen
                let firstByteCb: (@Sendable () -> Void)?
                if !didNotifyFirstByte {
                    didNotifyFirstByte = true
                    firstByteUptime = ProcessInfo.processInfo.systemUptime
                    firstByteCb = pipeOnFirstByte
                    pipeOnFirstByte = nil
                } else {
                    firstByteCb = nil
                }
                let (taskToResume, timeoutToCancel) = checkResumeLocked()
                lock.unlock()

                timeoutToCancel?.cancel()
                taskToResume?.resume()
                firstByteCb?()

                conn.send(content: batch, completion: .contentProcessed { [weak self] err in
                    guard let self else { return }
                    var taskToCancel: URLSessionDataTask? = nil
                    var sessionToInvalidate: URLSession? = nil
                    var wasSuspended = false
                    var taskToResumeAfterSend: URLSessionDataTask? = nil
                    var timeoutToCancelAfterSend: DispatchWorkItem? = nil

                    self.lock.lock()
                    self.inFlightSends = max(0, self.inFlightSends - 1)
                    self.inFlightBytes = max(0, self.inFlightBytes - batchLen)
                    if err != nil {
                        self.writeFailed = true
                        if !self.cancelled {
                            self.cancelled = true
                            self.completed = true
                            self.bufferQueue.removeAll()
                            self.queueHead = 0
                            self.bufferedBytes = 0
                            wasSuspended = self.isSuspended
                            self.isSuspended = false
                            timeoutToCancelAfterSend = self.suspendTimeoutItem
                            self.suspendTimeoutItem = nil
                            taskToCancel = self.task
                            self.task = nil
                            sessionToInvalidate = self.delegateSession
                            self.delegateSession = nil
                        }
                    } else {
                        self.totalSentBytes += Int64(batchLen)
                        let res = self.checkResumeLocked()
                        taskToResumeAfterSend = res.0
                        timeoutToCancelAfterSend = res.1
                    }
                    self.lock.unlock()

                    timeoutToCancelAfterSend?.cancel()
                    taskToResumeAfterSend?.resume()
                    if wasSuspended {
                        taskToCancel?.resume()
                    }
                    taskToCancel?.cancel()
                    sessionToInvalidate?.invalidateAndCancel()
                    self.drainPipe()
                })

                lock.lock()
                continue
            }
            if completed && queueHead >= bufferQueue.count && inFlightSends == 0 {
                let finish = finishPipeLocked()
                isDraining = false
                lock.unlock()
                finish?()
                return
            }
            isDraining = false
            lock.unlock()
            return
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        let isCanceled = cancelled
        let cont = responseContinuation
        responseContinuation = nil
        lock.unlock()

        if isCanceled {
            cont?.resume(throwing: URLError(.cancelled))
            completionHandler(.cancel)
            session.invalidateAndCancel()
            return
        }

        if let http = response as? HTTPURLResponse {
            cont?.resume(returning: (http, dataTask))
            completionHandler(.allow)
        } else {
            cont?.resume(throwing: URLError(.badServerResponse))
            completionHandler(.cancel)
            session.finishTasksAndInvalidate()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }

        var flushedBytes: Int64 = 0
        var shouldSuspend = false
        var newTimeoutItem: DispatchWorkItem? = nil
        var shouldDrain = false

        lock.lock()
        if cancelled {
            lock.unlock()
            dataTask.cancel()
            return
        }
        pendingReportedBytes += Int64(data.count)
        if pendingReportedBytes >= Self.bytesReportBatchThreshold {
            flushedBytes = pendingReportedBytes
            pendingReportedBytes = 0
        }
        bufferQueue.append(data)
        bufferedBytes += data.count
        shouldDrain = (pipeConn != nil)
        let totalPending = bufferedBytes + inFlightBytes
        if totalPending >= Self.highWaterBytes && !isSuspended {
            isSuspended = true
            shouldSuspend = true
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if self.isCurrentlySuspended {
                    self.cancelActiveTask()
                }
            }
            suspendTimeoutItem?.cancel()
            suspendTimeoutItem = item
            newTimeoutItem = item
        }
        lock.unlock()

        if flushedBytes > 0 {
            onBytesRead?(flushedBytes)
        }
        if shouldSuspend {
            dataTask.suspend()
            if let item = newTimeoutItem {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60.0, execute: item)
            }
        }
        if shouldDrain {
            drainPipe()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        completed = true
        let timeoutItem = suspendTimeoutItem
        suspendTimeoutItem = nil
        if !cancelled {
            completionError = error
        }
        let respCont = responseContinuation
        responseContinuation = nil
        let isCanceled = cancelled
        let flushedBytes = pendingReportedBytes
        pendingReportedBytes = 0
        let hasPipe = (pipeConn != nil)
        lock.unlock()

        if flushedBytes > 0 {
            onBytesRead?(flushedBytes)
        }
        timeoutItem?.cancel()

        if let error, !isCanceled {
            respCont?.resume(throwing: error)
        } else {
            respCont?.resume(throwing: isCanceled ? URLError(.cancelled) : URLError(.cannotParseResponse))
        }
        if hasPipe {
            drainPipe()
        }
        session.finishTasksAndInvalidate()
    }
}

enum BufferedHeadRange {
    static func read(_ data: Data, start: Int64, end: Int64, total: Int64,
                     headEnd: Int64, contentRange: String?) -> Data? {
        guard start > 0, end >= start, end < total, end <= headEnd,
              end < Int64(data.count),
              contentRange == "bytes 0-\(min(headEnd, total - 1))/\(total)" else { return nil }
        return data.subdata(in: Int(start)..<Int(end + 1))
    }
}

/// 流式头部预热下载器，支持播放时接管已到达与后续字节。
private final class InFlightHeadPrewarm: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let itemId: String
    private let rangeStart: Int64
    private let streamURL: URL
    private let redirectCacheKey: String
    private let headers: [String: String]
    let headEndInclusive: Int64
    private let onCompleted: (_ data: Data, _ totalLength: Int64?, _ etag: String?, _ lastModified: String?, _ succeeded: Bool) -> Void

    private let lock = NSLock()
    private var buffer = Data()
    private var headContentRange: String?
    private var totalLength: Int64?
    private var etag: String?
    private var lastModified: String?
    private var finalURL: URL?
    private var finished = false
    private var failed = false
    private var cancelled = false
    private var dataWaiters: [CheckedContinuation<Void, Never>] = []
    private var metaWaiters: [CheckedContinuation<Int64?, Never>] = []
    private var session: URLSession?
    private var task: URLSessionDataTask?

    init(
        itemId: String,
        streamURL: URL,
        redirectCacheKey: String,
        headers: [String: String],
        rangeStart: Int64 = 0,
        headEndInclusive: Int64,
        initialTotalLength: Int64?,
        initialEtag: String?,
        initialLastModified: String?,
        onCompleted: @escaping (_ data: Data, _ totalLength: Int64?, _ etag: String?, _ lastModified: String?, _ succeeded: Bool) -> Void
    ) {
        self.itemId = itemId
        self.streamURL = streamURL
        self.redirectCacheKey = redirectCacheKey
        self.headers = headers
        self.rangeStart = rangeStart
        self.headEndInclusive = max(0, headEndInclusive)
        self.totalLength = (initialTotalLength ?? 0) > 0 ? initialTotalLength : nil
        self.etag = initialEtag
        self.lastModified = initialLastModified
        self.onCompleted = onCompleted
        super.init()
    }

    func start() {
        var req = URLRequest(url: streamURL)
        req.httpMethod = "GET"
        req.timeoutInterval = PlaybackStartupPolicy.upstreamTimeout
        req.assumesHTTP3Capable = false
        req.setValue("bytes=\(rangeStart)-\(headEndInclusive)", forHTTPHeaderField: "Range")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = PlaybackStartupPolicy.upstreamTimeout
        cfg.timeoutIntervalForResource = 25.0
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        let t = s.dataTask(with: req)
        if rangeStart > 0 { t.priority = URLSessionTask.lowPriority }
        lock.lock()
        if cancelled {
            lock.unlock()
            s.invalidateAndCancel()
            return
        }
        self.session = s
        self.task = t
        lock.unlock()
        t.resume()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        finished = true
        let t = task
        let s = session
        task = nil
        session = nil
        let dWaiters = dataWaiters
        dataWaiters.removeAll()
        let mWaiters = metaWaiters
        metaWaiters.removeAll()
        let curTotal = totalLength
        lock.unlock()

        t?.cancel()
        s?.invalidateAndCancel()
        for w in dWaiters { w.resume() }
        for w in mWaiters { w.resume(returning: curTotal) }
    }

    func currentTotalLength() -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        return totalLength
    }

    func snapshotState() -> (finished: Bool, failed: Bool, bytesReceived: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (finished, failed, buffer.count)
    }

    func matches(_ session: LocalStreamProxy.SessionConfig) -> Bool {
        session.itemId == itemId && session.upstreamURL.absoluteString == redirectCacheKey && session.headers == headers
    }

    func resumeBytes(session: LocalStreamProxy.SessionConfig, start: Int64, end: Int64, total: Int64) -> Data? {
        guard rangeStart > 0, start >= rangeStart, start <= headEndInclusive, end >= start,
              session.isGallery, matches(session) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled, !failed, total == totalLength, headContentRange != nil else { return nil }
        let lower = Int(start - rangeStart)
        let upper = min(buffer.count, Int(min(end, headEndInclusive) - rangeStart + 1))
        guard lower < upper else { return nil }
        return buffer.subdata(in: lower..<upper)
    }

    func readyRange(session: LocalStreamProxy.SessionConfig, start: Int64, end: Int64, total: Int64) -> Data? {
        guard end <= headEndInclusive, session.isGallery, matches(session) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled, !failed, !finished else { return nil }
        return BufferedHeadRange.read(buffer, start: start, end: end, total: total,
                                      headEnd: headEndInclusive, contentRange: headContentRange)
    }

    func waitForMetadata(timeoutMs: Int = 6500) async -> Int64? {
        lock.lock()
        if let totalLength, totalLength > 0 {
            lock.unlock()
            return totalLength
        }
        if finished {
            lock.unlock()
            return totalLength
        }
        lock.unlock()

        return await withCheckedContinuation { cont in
            let resumeLock = NSLock()
            var resumed = false
            let finishOnce: (Int64?) -> Void = { val in
                resumeLock.lock()
                let should = !resumed
                resumed = true
                resumeLock.unlock()
                if should {
                    cont.resume(returning: val)
                }
            }

            self.lock.lock()
            if let totalLength = self.totalLength, totalLength > 0 {
                self.lock.unlock()
                finishOnce(totalLength)
                return
            }
            if self.finished {
                let t = self.totalLength
                self.lock.unlock()
                finishOnce(t)
                return
            }
            self.metaWaiters.append(cont)
            // 使用直接唤醒路径：若超时仍未收到响应头，不重复 resume cont
            self.lock.unlock()

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(max(100, timeoutMs))) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let t = self.totalLength
                let hasWaiter = !self.metaWaiters.isEmpty
                if hasWaiter {
                    let waiters = self.metaWaiters
                    self.metaWaiters.removeAll()
                    self.lock.unlock()
                    for w in waiters { w.resume(returning: t) }
                } else {
                    self.lock.unlock()
                }
            }
        }
    }

    func readChunk(from offset: Int, maxLength: Int) async -> Data? {
        guard offset >= 0, maxLength > 0 else { return nil }
        while true {
            lock.lock()
            if buffer.count > offset {
                let end = min(buffer.count, offset + maxLength)
                let slice = Data(buffer[offset..<end])
                lock.unlock()
                return slice
            }
            if finished {
                lock.unlock()
                return nil
            }
            lock.unlock()

            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                self.lock.lock()
                if self.buffer.count > offset || self.finished {
                    self.lock.unlock()
                    cont.resume()
                    return
                }
                self.dataWaiters.append(cont)
                self.lock.unlock()
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            completionHandler(.cancel)
            return
        }
        let parsedTotal = PlaybackPrewarmer.parseTotalLength(from: http)
        if rangeStart > 0 {
            guard http.statusCode == 206, let parsedTotal, parsedTotal == totalLength,
                  http.value(forHTTPHeaderField: "Content-Range") == "bytes \(rangeStart)-\(headEndInclusive)/\(parsedTotal)",
                  (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity"
            else { completionHandler(.cancel); return }
            lock.withLock { headContentRange = http.value(forHTTPHeaderField: "Content-Range") }
            completionHandler(.allow)
            return
        }
        let resolvedURL = http.url ?? streamURL
        let respEtag = http.value(forHTTPHeaderField: "ETag")
        let respLastMod = http.value(forHTTPHeaderField: "Last-Modified")

        lock.lock()
        if http.statusCode == 206,
           (http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity" {
            headContentRange = http.value(forHTTPHeaderField: "Content-Range")
        }
        if let parsedTotal, parsedTotal > 0 {
            totalLength = parsedTotal
        }
        if let respEtag, !respEtag.isEmpty { etag = respEtag }
        if let respLastMod, !respLastMod.isEmpty { lastModified = respLastMod }
        finalURL = resolvedURL
        let effectiveTotal = totalLength
        let effectiveEtag = etag
        let effectiveLastMod = lastModified
        let mWaiters = metaWaiters
        metaWaiters.removeAll()
        lock.unlock()

        PlaybackPrewarmer.shared.redirectCache.put(
            key: redirectCacheKey,
            entry: PrewarmedRedirectEntry(
                finalURL: resolvedURL,
                totalLength: effectiveTotal,
                etag: effectiveEtag,
                lastModified: effectiveLastMod,
                cachedAt: Date()
            )
        )

        for w in mWaiters { w.resume(returning: effectiveTotal) }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        if rangeStart > 0 && Int64(data.count) > headEndInclusive - rangeStart + 1 - Int64(buffer.count) {
            failed = true
            lock.unlock()
            dataTask.cancel()
            return
        }
        buffer.append(data)
        let waiters = dataWaiters
        dataWaiters.removeAll()
        lock.unlock()

        for w in waiters { w.resume() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let wasCancelled = cancelled
        finished = true
        if error != nil && !wasCancelled && (buffer.isEmpty || rangeStart > 0) {
            failed = true
        }
        let capturedData = buffer
        let capturedTotal = totalLength
        let capturedEtag = etag
        let capturedLastMod = lastModified
        let succeeded = (error == nil && !wasCancelled && !capturedData.isEmpty)
        let dWaiters = dataWaiters
        dataWaiters.removeAll()
        let mWaiters = metaWaiters
        metaWaiters.removeAll()
        self.task = nil
        self.session = nil
        lock.unlock()

        for w in dWaiters { w.resume() }
        for w in mWaiters { w.resume(returning: capturedTotal) }
        if !wasCancelled {
            onCompleted(capturedData, capturedTotal, capturedEtag, capturedLastMod, succeeded)
        }
        session.finishTasksAndInvalidate()
    }
}

/// 原生 NWConnection HTTP/1.1 单流双缓冲透传器：
/// - 强制 TLS ALPN 仅声明 `http/1.1`（与 SenPlayer / mpv 直连同协议栈，彻底绕开 Apple URLSession HTTP/2 流控窗口 10MB/s 限速）；
/// - 单条连续 Range 长流（不切小分片，不触发后端 Google Drive 代理重复建连）；
/// - 读写双缓冲流水线（最多 2 批 × 256KB = 512KB 内存峰值，零停等且天然端到端 TCP 背压）。
private final class Http11DirectStreamRelay: @unchecked Sendable {
    struct RunOutcome {
        let sentBytes: Int64
        let firstByteUptime: TimeInterval?
        let lastStatus: Int
        let fallbackURLSession: Bool
        let timedOut: Bool
    }

    private let queue: DispatchQueue
    private let session: LocalStreamProxy.SessionConfig
    private let reqStart: Int64
    private let reqEnd: Int64?
    private let hasRangeHeader: Bool
    private let onBytesRead: (@Sendable (Int64) -> Void)?
    private let onSessionURLUpdated: (@Sendable (URL) -> Void)?
    private let isActive: @Sendable () -> Bool

    private let lock = NSLock()
    private var cancelled = false
    private var currentUpstream: NWConnection?
    private var currentUpstreamURL: URL
    private var didRefreshAuth = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    init(
        queue: DispatchQueue,
        session: LocalStreamProxy.SessionConfig,
        reqStart: Int64,
        reqEnd: Int64?,
        hasRangeHeader: Bool,
        onBytesRead: (@Sendable (Int64) -> Void)?,
        onSessionURLUpdated: (@Sendable (URL) -> Void)?,
        isActive: @escaping @Sendable () -> Bool
    ) {
        self.queue = queue
        self.session = session
        self.reqStart = reqStart
        self.reqEnd = reqEnd
        self.hasRangeHeader = hasRangeHeader
        self.onBytesRead = onBytesRead
        self.onSessionURLUpdated = onSessionURLUpdated
        self.isActive = isActive
        self.currentUpstreamURL = session.upstreamURL
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let up = currentUpstream
        currentUpstream = nil
        lock.unlock()
        up?.stateUpdateHandler = nil
        up?.cancel()
    }

    private func setCurrentUpstream(_ conn: NWConnection?) {
        lock.lock()
        let old = currentUpstream
        let alreadyCancelled = cancelled
        currentUpstream = alreadyCancelled ? nil : conn
        lock.unlock()
        if old !== conn {
            old?.stateUpdateHandler = nil
            old?.cancel()
        }
        if alreadyCancelled {
            conn?.stateUpdateHandler = nil
            conn?.cancel()
        }
    }

    func run(
        downstream: NWConnection,
        prefix: Task<Int64, Never>?,
        sendResponseHeaders: Bool,
        onFirstByte: @escaping @Sendable () -> Void
    ) async -> RunOutcome {
        var totalSentBytes: Int64 = 0
        var firstByteUptime: TimeInterval? = nil
        var headersAlreadySent = !sendResponseHeaders
        var overallExpectedBytes: Int64? = nil
        var lastGoodStatus: Int = 0
        var resumeAttempt = 0
        let maxResumeAttempts = 3

        // 初始建连、重定向与响应头共用一个截止时间。传输中的断点续连重新计时。
        let startupDeadline = ProcessInfo.processInfo.systemUptime + PlaybackStartupPolicy.upstreamTimeout
        resumeLoop: while resumeAttempt <= maxResumeAttempts {
            let deadline = totalSentBytes > 0 ? ProcessInfo.processInfo.systemUptime + PlaybackStartupPolicy.upstreamTimeout : startupDeadline
            var authAttempt = 0
            while authAttempt < 2 {
                guard !isCancelled, isActive() else {
                    return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: lastGoodStatus, fallbackURLSession: false, timedOut: false)
                }
                authAttempt += 1

                let curStart = reqStart + totalSentBytes
                let curHasRange = hasRangeHeader || (totalSentBytes > 0)
                if let end = reqEnd, curStart > end {
                    return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: lastGoodStatus, fallbackURLSession: false, timedOut: false)
                }

                let baseURL: URL = {
                    lock.lock()
                    defer { lock.unlock() }
                    return currentUpstreamURL
                }()
                var targetURL = PlaybackPrewarmer.shared.redirectCache.get(key: baseURL.absoluteString)?.finalURL ?? baseURL
                var redirectCount = 0

                redirectLoop: while redirectCount <= 5 {
                    guard !isCancelled, isActive() else {
                        return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: lastGoodStatus, fallbackURLSession: false, timedOut: false)
                    }
                    guard let scheme = targetURL.scheme?.lowercased(),
                          (scheme == "https" || scheme == "http"),
                          let host = targetURL.host, !host.isEmpty else {
                        return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: lastGoodStatus, fallbackURLSession: !headersAlreadySent, timedOut: false)
                    }

                    let isHttps = (scheme == "https")
                    let defaultPort = isHttps ? 443 : 80
                    let portVal = targetURL.port ?? defaultPort
                    guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: portVal)) else {
                        return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: lastGoodStatus, fallbackURLSession: !headersAlreadySent, timedOut: false)
                    }

                    let tcpOptions = NWProtocolTCP.Options()
                    tcpOptions.noDelay = true
                    tcpOptions.enableKeepalive = true
                    tcpOptions.connectionTimeout = 7
                    let params: NWParameters
                    if isHttps {
                        let tlsOptions = NWProtocolTLS.Options()
                        sec_protocol_options_add_tls_application_protocol(tlsOptions.securityProtocolOptions, "http/1.1")
                        sec_protocol_options_set_tls_resumption_enabled(tlsOptions.securityProtocolOptions, true)
                        sec_protocol_options_set_tls_tickets_enabled(tlsOptions.securityProtocolOptions, true)
                        params = NWParameters(tls: tlsOptions, tcp: tcpOptions)
                    } else {
                        params = NWParameters(tls: nil, tcp: tcpOptions)
                    }

                    let upstream = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
                    setCurrentUpstream(upstream)

                    let remaining = deadline - ProcessInfo.processInfo.systemUptime
                    guard remaining > 0 else {
                        setCurrentUpstream(nil)
                        return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime,
                                          lastStatus: lastGoodStatus, fallbackURLSession: false, timedOut: true)
                    }
                    let connected = await waitReady(conn: upstream, timeoutSec: remaining)
                    if !connected {
                        setCurrentUpstream(nil)
                        if isCancelled || !isActive() {
                            return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: lastGoodStatus, fallbackURLSession: false, timedOut: false)
                        }
                        if ProcessInfo.processInfo.systemUptime >= deadline {
                            return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime,
                                              lastStatus: lastGoodStatus, fallbackURLSession: false, timedOut: true)
                        }
                        if headersAlreadySent && resumeAttempt < maxResumeAttempts {
                            resumeAttempt += 1
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            continue resumeLoop
                        }
                        // 建连/TLS 失败（如手动 HTTP 代理环境或自签证书）无缝回退 URLSession 兜底
                        return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: lastGoodStatus, fallbackURLSession: !headersAlreadySent, timedOut: false)
                    }

                    // 构造原汁原味的 HTTP/1.1 GET 请求（严格保留 percent-encoding，绝不切小分片）
                    let comps = URLComponents(url: targetURL, resolvingAgainstBaseURL: true)
                    let rawPath = (comps?.percentEncodedPath.isEmpty == false) ? comps!.percentEncodedPath : "/"
                    let reqTarget: String
                    if let q = comps?.percentEncodedQuery, !q.isEmpty {
                        reqTarget = "\(rawPath)?\(q)"
                    } else {
                        reqTarget = rawPath
                    }
                    let hostHeader = (portVal == defaultPort) ? host : "\(host):\(portVal)"
                    var reqText = "GET \(reqTarget) HTTP/1.1\r\n"
                    reqText += "Host: \(hostHeader)\r\n"
                    reqText += "User-Agent: LiuguangPlayer/1.0\r\n"
                    reqText += "Accept: */*\r\n"
                    reqText += "Accept-Encoding: identity\r\n"
                    if curHasRange {
                        let rangeVal = reqEnd.map { "bytes=\(curStart)-\($0)" } ?? "bytes=\(curStart)-"
                        reqText += "Range: \(rangeVal)\r\n"
                    }
                    let isSameHostAsBase = (baseURL.host?.lowercased() == host.lowercased())
                    for (k, v) in session.headers {
                        let lk = k.lowercased()
                        if lk == "host" || lk == "range" || lk == "accept-encoding" || lk == "connection" || lk == "user-agent" {
                            continue
                        }
                        if !isSameHostAsBase && (lk == "x-emby-authorization" || lk == "authorization") {
                            continue
                        }
                        reqText += "\(k): \(v)\r\n"
                    }
                    reqText += "Connection: close\r\n\r\n"

                    guard await sendData(Data(reqText.utf8), on: upstream) else {
                        setCurrentUpstream(nil)
                        if headersAlreadySent && resumeAttempt < maxResumeAttempts && !isCancelled && isActive() {
                            resumeAttempt += 1
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            continue resumeLoop
                        }
                        return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: lastGoodStatus, fallbackURLSession: !headersAlreadySent, timedOut: false)
                    }

                    guard let parsed = await readResponseHeaders(on: upstream, timeoutSec: deadline - ProcessInfo.processInfo.systemUptime) else {
                        setCurrentUpstream(nil)
                        if isCancelled || !isActive() {
                            return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: lastGoodStatus, fallbackURLSession: false, timedOut: false)
                        }
                        if ProcessInfo.processInfo.systemUptime >= deadline {
                            return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime,
                                              lastStatus: lastGoodStatus, fallbackURLSession: false, timedOut: true)
                        }
                        if headersAlreadySent && resumeAttempt < maxResumeAttempts {
                            resumeAttempt += 1
                            try? await Task.sleep(nanoseconds: 250_000_000)
                            continue resumeLoop
                        }
                        return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: lastGoodStatus, fallbackURLSession: !headersAlreadySent, timedOut: !headersAlreadySent)
                    }

                    let status = parsed.statusCode
                    // 301/302/303/307/308 跟跳
                    if [301, 302, 303, 307, 308].contains(status),
                       let loc = parsed.headers["location"], !loc.isEmpty,
                       let nextURL = URL(string: loc, relativeTo: targetURL)?.absoluteURL {
                        setCurrentUpstream(nil)
                        targetURL = nextURL
                        redirectCount += 1
                        continue redirectLoop
                    }

                    // 401/403/410 清 302 缓存并换新 PlaybackInfo 重试
                    if [401, 403, 410].contains(status) {
                        setCurrentUpstream(nil)
                        PlaybackPrewarmer.shared.redirectCache.invalidate(key: baseURL.absoluteString)
                        let shouldRefresh: Bool = {
                            lock.lock()
                            defer { lock.unlock() }
                            if didRefreshAuth { return false }
                            didRefreshAuth = true
                            return true
                        }()
                        if shouldRefresh, let refresh = session.refreshCallback, let newURL = await refresh() {
                            lock.lock()
                            currentUpstreamURL = newURL
                            lock.unlock()
                            onSessionURLUpdated?(newURL)
                            break redirectLoop
                        }
                        return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: status, fallbackURLSession: false, timedOut: false)
                    }

                    // chunked 或非 2xx 回退 URLSession 兜底
                    if let te = parsed.headers["transfer-encoding"]?.lowercased(), te.contains("chunked") {
                        setCurrentUpstream(nil)
                        return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: status, fallbackURLSession: !headersAlreadySent, timedOut: false)
                    }
                    guard (200...299).contains(status) else {
                        setCurrentUpstream(nil)
                        if status == 404 {
                            PlaybackPrewarmer.shared.redirectCache.invalidate(key: baseURL.absoluteString)
                        }
                        return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: status, fallbackURLSession: !headersAlreadySent, timedOut: false)
                    }
                    if headersAlreadySent && status != 206 {
                        setCurrentUpstream(nil)
                        return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: status, fallbackURLSession: false, timedOut: false)
                    }
                    if let prefix {
                        // 可以提前建连及读取响应头，但前段全部写完且偏移吻合后才向 mpv 交付续段。
                        guard parsed.headers["content-range"]?.lowercased().hasPrefix("bytes \(curStart)-") == true,
                              await prefix.value == reqStart, !isCancelled, isActive() else {
                            setCurrentUpstream(nil)
                            return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime,
                                              lastStatus: status, fallbackURLSession: false, timedOut: false)
                        }
                    }
                    lastGoodStatus = status

                    // 缓存 302 最终直链与元信息
                    let parsedTotal = Self.parseTotalLength(headers: parsed.headers, statusCode: status)
                    session.diskCache?.updateTotalLength(parsedTotal)
                    PlaybackPrewarmer.shared.redirectCache.put(
                        key: baseURL.absoluteString,
                        entry: PrewarmedRedirectEntry(
                            finalURL: targetURL,
                            totalLength: parsedTotal,
                            etag: parsed.headers["etag"],
                            lastModified: parsed.headers["last-modified"],
                            cachedAt: Date()
                        )
                    )

                    let expectedBodyBytes: Int64? = parsed.headers["content-length"].flatMap { Int64($0) }
                    if overallExpectedBytes == nil, let expectedBodyBytes {
                        overallExpectedBytes = expectedBodyBytes
                    }

                    // 下发本地响应头（若尚未发送）
                    if !headersAlreadySent {
                        let statusText = (status == 206) ? "206 Partial Content" : "200 OK"
                        var outHeader = "HTTP/1.1 \(statusText)\r\nAccept-Ranges: bytes\r\n"
                        let ct = parsed.headers["content-type"] ?? "application/octet-stream"
                        outHeader += "Content-Type: \(ct)\r\n"
                        if let cr = parsed.headers["content-range"] {
                            outHeader += "Content-Range: \(cr)\r\n"
                        }
                        if let cl = parsed.headers["content-length"] {
                            outHeader += "Content-Length: \(cl)\r\n"
                        }
                        outHeader += "Connection: close\r\n\r\n"
                        guard await sendData(Data(outHeader.utf8), on: downstream) else {
                            setCurrentUpstream(nil)
                            return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: status, fallbackURLSession: false, timedOut: false)
                        }
                        headersAlreadySent = true
                    }

                    let pumpExpected: Int64? = overallExpectedBytes.map { max(0, $0 - totalSentBytes) } ?? expectedBodyBytes
                    let (sent, fbUptime, downstreamFailed, _) = await pumpBody(
                        upstream: upstream,
                        downstream: downstream,
                        streamBaseOffset: curStart,
                        initialChunk: parsed.leftoverBody,
                        expectedBodyBytes: pumpExpected,
                        capture: session.indexCache?.capture(
                            start: curStart, end: reqEnd, total: session.knownTotalLength,
                            status: status, headers: parsed.headers
                        ),
                        diskCache: session.diskCache,
                        onFirstByte: onFirstByte
                    )
                    setCurrentUpstream(nil)
                    totalSentBytes += sent
                    if firstByteUptime == nil {
                        firstByteUptime = fbUptime
                    }

                    // 上游中途断网/停滞但下游 mpv 仍在线且数据未传完：从精确偏移无缝透明续传，避免画面“断网卡死”
                    let incomplete = overallExpectedBytes.map { totalSentBytes < $0 } ?? false
                    if incomplete && !downstreamFailed && !isCancelled && isActive() && resumeAttempt < maxResumeAttempts {
                        resumeAttempt += 1
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        continue resumeLoop
                    }

                    return RunOutcome(
                        sentBytes: totalSentBytes,
                        firstByteUptime: firstByteUptime,
                        lastStatus: status,
                        fallbackURLSession: false,
                        timedOut: false
                    )
                }
            }
            break resumeLoop
        }
        setCurrentUpstream(nil)
        return RunOutcome(sentBytes: totalSentBytes, firstByteUptime: firstByteUptime, lastStatus: lastGoodStatus, fallbackURLSession: !headersAlreadySent, timedOut: false)
    }

    private func waitReady(conn: NWConnection, timeoutSec: TimeInterval) async -> Bool {
        await withCheckedContinuation { cont in
            let stateLock = NSLock()
            var resumed = false
            let finish: (Bool) -> Void = { ok in
                stateLock.lock()
                let should = !resumed
                resumed = true
                stateLock.unlock()
                guard should else { return }
                conn.stateUpdateHandler = nil
                if !ok {
                    conn.cancel()
                }
                cont.resume(returning: ok)
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed, .cancelled:
                    finish(false)
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeoutSec) {
                finish(false)
            }
        }
    }

    private func sendData(_ data: Data, on conn: NWConnection) async -> Bool {
        await withCheckedContinuation { cont in
            conn.send(content: data, completion: .contentProcessed { err in
                cont.resume(returning: err == nil)
            })
        }
    }

    private struct ParsedHttpHeaders {
        let statusCode: Int
        let headers: [String: String]
        let leftoverBody: Data
    }

    private func readResponseHeaders(on conn: NWConnection, timeoutSec: TimeInterval) async -> ParsedHttpHeaders? {
        let deadline = ProcessInfo.processInfo.systemUptime + timeoutSec
        let delimiter = Data("\r\n\r\n".utf8)
        var acc = Data()
        while acc.count <= 65_536 {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            if remaining <= 0 || isCancelled || !isActive() {
                return nil
            }
            guard let (chunk, isComplete) = await receiveOnce(on: conn, maxLen: 65_536, timeoutSec: remaining) else {
                return nil
            }
            if let chunk, !chunk.isEmpty {
                acc.append(chunk)
                if let range = acc.range(of: delimiter) {
                    let headerData = acc[..<range.lowerBound]
                    let leftover = Data(acc[range.upperBound...])
                    guard let headerStr = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .isoLatin1) else {
                        return nil
                    }
                    let lines = headerStr.components(separatedBy: "\r\n")
                    guard let statusLine = lines.first else { return nil }
                    let parts = statusLine.split(separator: " ")
                    guard parts.count >= 2, let code = Int(parts[1]) else { return nil }
                    var hdrs: [String: String] = [:]
                    for line in lines.dropFirst() {
                        if let colon = line.firstIndex(of: ":") {
                            let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                            let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                            if !k.isEmpty {
                                hdrs[k] = v
                            }
                        }
                    }
                    return ParsedHttpHeaders(statusCode: code, headers: hdrs, leftoverBody: leftover)
                }
            }
            if isComplete {
                return nil
            }
        }
        return nil
    }

    private func receiveOnce(on conn: NWConnection, maxLen: Int, timeoutSec: TimeInterval) async -> (Data?, Bool)? {
        await withCheckedContinuation { cont in
            let rLock = NSLock()
            var resumed = false
            let finish: ((Data?, Bool)?) -> Void = { val in
                rLock.lock()
                let should = !resumed
                resumed = true
                rLock.unlock()
                guard should else { return }
                cont.resume(returning: val)
            }

            conn.receive(minimumIncompleteLength: 1, maximumLength: maxLen) { data, _, isComplete, err in
                if err != nil {
                    finish(nil)
                } else {
                    finish((data, isComplete))
                }
            }
            queue.asyncAfter(deadline: .now() + max(0.05, timeoutSec)) {
                finish(nil)
            }
        }
    }

    /// 双缓冲零停等直通泵：最多 2 批 × 256KB 在途，读写完全并行，峰值内存 ≤ 512KB；
    /// 下游空闲等待但上游 8 秒无字节返回时自动判定半开断流并触发外层透明断点续传。
    private func pumpBody(
        upstream: NWConnection,
        downstream: NWConnection,
        streamBaseOffset: Int64,
        initialChunk: Data,
        expectedBodyBytes: Int64?,
        capture: MP4IndexCache.Capture?,
        diskCache: LocalStreamDiskCache?,
        onFirstByte: @escaping @Sendable () -> Void
    ) async -> (Int64, TimeInterval?, Bool, Bool) {
        await withCheckedContinuation { cont in
            final class PumpState: @unchecked Sendable {
                let lock = NSLock()
                var inFlightSends = 0
                var readPending = false
                var readSeq: UInt64 = 0
                var lastReadUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
                var stallTimer: DispatchSourceTimer? = nil
                var upstreamEOF = false
                var upstreamErrored = false
                var downstreamFailed = false
                var stopped = false
                var finished = false
                var receivedBytes: Int64 = 0
                var sentBytes: Int64 = 0
                var pendingReportBytes: Int64 = 0
                var firstByteUptime: TimeInterval? = nil
                var didNotifyFirstByte = false
            }

            let state = PumpState()
            let maxInFlight = 2
            let reportBatchThreshold: Int64 = 256 * 1024
            let onBytesRead = self.onBytesRead
            let pumpQueue = self.queue

            func finishIfNeeded() {
                var result: (Int64, TimeInterval?, Bool, Bool)? = nil
                var flushed: Int64 = 0
                var timerToCancel: DispatchSourceTimer? = nil
                state.lock.lock()
                if !state.finished && (state.stopped || (state.upstreamEOF && state.inFlightSends == 0)) {
                    state.finished = true
                    flushed = state.pendingReportBytes
                    state.pendingReportBytes = 0
                    timerToCancel = state.stallTimer
                    state.stallTimer = nil
                    result = (state.sentBytes, state.firstByteUptime, state.downstreamFailed, state.upstreamErrored)
                }
                state.lock.unlock()
                timerToCancel?.cancel()
                if flushed > 0 {
                    onBytesRead?(flushed)
                }
                if let result {
                    cont.resume(returning: result)
                }
            }

            // 单定时器看门狗（每 2 秒检查一次 8 秒停滞），彻底替代每包 asyncAfter 避免高码率下数千定时闭包风暴
            let watchdog = DispatchSource.makeTimerSource(queue: pumpQueue)
            watchdog.schedule(deadline: .now() + 2.0, repeating: 2.0)
            watchdog.setEventHandler {
                let now = ProcessInfo.processInfo.systemUptime
                state.lock.lock()
                let stalled = !state.finished && !state.stopped && state.readPending && (now - state.lastReadUptime >= 8.0)
                if stalled {
                    state.readPending = false
                    state.upstreamErrored = true
                    state.upstreamEOF = true
                }
                state.lock.unlock()
                if stalled {
                    upstream.cancel()
                    finishIfNeeded()
                }
            }
            state.lock.lock()
            state.stallTimer = watchdog
            state.lock.unlock()
            watchdog.resume()

            func scheduleReadIfNeeded() {
                state.lock.lock()
                if state.stopped || state.upstreamEOF || state.readPending || state.inFlightSends >= maxInFlight {
                    state.lock.unlock()
                    finishIfNeeded()
                    return
                }
                if self.isCancelled || !self.isActive() {
                    state.stopped = true
                    state.lock.unlock()
                    upstream.cancel()
                    finishIfNeeded()
                    return
                }
                state.readPending = true
                state.readSeq &+= 1
                state.lastReadUptime = ProcessInfo.processInfo.systemUptime
                let myReadSeq = state.readSeq
                state.lock.unlock()

                upstream.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { data, _, isComplete, err in
                    var chunkToSend: Data? = nil
                    var flushed: Int64 = 0
                    var notifyFB = false
                    var reachedExpected = false

                    state.lock.lock()
                    if state.readSeq != myReadSeq {
                        state.lock.unlock()
                        finishIfNeeded()
                        return
                    }
                    state.readPending = false
                    state.lastReadUptime = ProcessInfo.processInfo.systemUptime
                    if state.stopped {
                        state.lock.unlock()
                        finishIfNeeded()
                        return
                    }
                    if let data, !data.isEmpty {
                        var slice = data
                        if let expected = expectedBodyBytes {
                            let remain = expected - state.receivedBytes
                            if remain <= 0 {
                                slice = Data()
                            } else if Int64(slice.count) > remain {
                                slice = slice.prefix(Int(remain))
                            }
                        }
                        if !slice.isEmpty {
                            let writeOff = streamBaseOffset + state.receivedBytes
                            capture?.append(slice)
                            state.receivedBytes += Int64(slice.count)
                            state.pendingReportBytes += Int64(slice.count)
                            if state.pendingReportBytes >= reportBatchThreshold {
                                flushed = state.pendingReportBytes
                                state.pendingReportBytes = 0
                            }
                            if !state.didNotifyFirstByte {
                                state.didNotifyFirstByte = true
                                state.firstByteUptime = ProcessInfo.processInfo.systemUptime
                                notifyFB = true
                            }
                            state.inFlightSends += 1
                            chunkToSend = slice
                            if let dc = diskCache {
                                // 锁外直接落盘（文件尾索引块允许超预算写入，避免重复回源查 MKV Cues）
                                let isTail = (dc.currentTotalLength().map { $0 - writeOff <= 4 * 1024 * 1024 } ?? false)
                                state.lock.unlock()
                                dc.write(offset: writeOff, data: slice, allowOverBudget: isTail)
                                state.lock.lock()
                            }
                        }
                        if let expected = expectedBodyBytes, state.receivedBytes >= expected {
                            reachedExpected = true
                        }
                    }
                    if err != nil {
                        state.upstreamErrored = true
                        state.upstreamEOF = true
                    } else if isComplete || reachedExpected {
                        state.upstreamEOF = true
                    }
                    state.lock.unlock()

                    if flushed > 0 {
                        onBytesRead?(flushed)
                    }
                    if notifyFB {
                        onFirstByte()
                    }
                    if let chunk = chunkToSend {
                        let len = Int64(chunk.count)
                        downstream.send(content: chunk, completion: .contentProcessed { sendErr in
                            state.lock.lock()
                            state.inFlightSends = max(0, state.inFlightSends - 1)
                            if sendErr != nil {
                                state.downstreamFailed = true
                                state.stopped = true
                            } else {
                                state.sentBytes += len
                            }
                            let shouldCancelUp = state.stopped
                            state.lock.unlock()
                            if shouldCancelUp {
                                upstream.cancel()
                            }
                            scheduleReadIfNeeded()
                        })
                    }
                    scheduleReadIfNeeded()
                }
            }

            if !initialChunk.isEmpty {
                var slice = initialChunk
                if let expected = expectedBodyBytes, Int64(slice.count) > expected {
                    slice = slice.prefix(Int(expected))
                }
                if !slice.isEmpty {
                    capture?.append(slice)
                    diskCache?.write(offset: streamBaseOffset, data: slice)
                    state.lock.lock()
                    state.receivedBytes += Int64(slice.count)
                    state.pendingReportBytes += Int64(slice.count)
                    state.didNotifyFirstByte = true
                    state.firstByteUptime = ProcessInfo.processInfo.systemUptime
                    state.inFlightSends += 1
                    if let expected = expectedBodyBytes, state.receivedBytes >= expected {
                        state.upstreamEOF = true
                    }
                    state.lock.unlock()
                    onFirstByte()
                    let len = Int64(slice.count)
                    downstream.send(content: slice, completion: .contentProcessed { sendErr in
                        state.lock.lock()
                        state.inFlightSends = max(0, state.inFlightSends - 1)
                        if sendErr != nil {
                            state.downstreamFailed = true
                            state.stopped = true
                        } else {
                            state.sentBytes += len
                        }
                        let shouldCancelUp = state.stopped
                        state.lock.unlock()
                        if shouldCancelUp {
                            upstream.cancel()
                        }
                        scheduleReadIfNeeded()
                    })
                }
            }
            scheduleReadIfNeeded()
        }
    }

    private static func parseTotalLength(headers: [String: String], statusCode: Int) -> Int64? {
        if let cr = headers["content-range"], let slashIdx = cr.lastIndex(of: "/") {
            let totalStr = cr[cr.index(after: slashIdx)...].trimmingCharacters(in: .whitespaces)
            if let total = Int64(totalStr), total > 0 {
                return total
            }
        }
        if statusCode == 200, let cl = headers["content-length"], let total = Int64(cl), total > 0 {
            return total
        }
        return nil
    }
}
