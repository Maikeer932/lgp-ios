import Darwin
import Foundation
import Network

/// 基于 POSIX `pread` / `pwrite` 的会话级磁盘稀疏缓存（`cache-on-disk`）：
/// - 配合 `SingleDiskStreamProducer` 实现真正的**单流**“上游 → 磁盘缓存 → 下游”解耦泵；
/// - 永远只有 1 条上游 TCP 连接（0 重复流量、0 并发抢速、0 双倍 TLS 发热）；
/// - 真正支持 Wi-Fi 1G / 移动 150M 落盘，RAM 峰值 < 512KB，创建即 `unlink` 退出/强杀永不残留垃圾文件；
/// - 区间表记录所有已落盘字节（包括文件头预热与 MKV 文件尾 Cues 索引），快进/后退/拖动零网络重连秒读。
final class LocalStreamDiskCache: @unchecked Sendable {
    let itemId: String
    let maxBytes: Int64

    private let metaLock = NSLock()
    private var fd: Int32 = -1
    private var isClosed = false
    private var activeIOOps = 0
    private var totalLength: Int64?
    /// 有序且互不重叠的已落盘半开区间 `[start, end)`
    private var intervals: [(start: Int64, end: Int64)] = []
    private var storedBytes: Int64 = 0
    /// 等待新数据写入的下游协程列表
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var producerEnded = false

    static func cacheDirectoryURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("lg_stream_disk_cache", isDirectory: true)
    }

    static func clearAllAsync() {
        guard let dir = cacheDirectoryURL() else { return }
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    init?(itemId: String, sessionId: String, maxBytes: Int64, knownTotalLength: Int64?) {
        guard maxBytes >= 16 * 1024 * 1024, let dir = Self.cacheDirectoryURL() else {
            return nil
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(sessionId).cache")
        let openedFd = url.path.withCString { cPath in
            Darwin.open(cPath, O_RDWR | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR)
        }
        guard openedFd >= 0 else { return nil }
        // 立刻 unlink：fd 打开期间可正常 pread/pwrite，关闭或崩溃后由内核自动回收磁盘空间
        url.path.withCString { _ = Darwin.unlink($0) }

        self.itemId = itemId
        self.maxBytes = maxBytes
        self.fd = openedFd
        self.totalLength = (knownTotalLength ?? 0) > 0 ? knownTotalLength : nil
    }

    deinit {
        close()
    }

    func updateTotalLength(_ total: Int64?) {
        guard let total, total > 0 else { return }
        metaLock.lock()
        if totalLength == nil {
            totalLength = total
        }
        metaLock.unlock()
    }

    func currentTotalLength() -> Int64? {
        metaLock.lock()
        defer { metaLock.unlock() }
        return totalLength
    }

    func currentStoredBytes() -> Int64 {
        metaLock.lock()
        defer { metaLock.unlock() }
        return storedBytes
    }

    func isFull() -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        return isClosed || storedBytes >= maxBytes
    }

    func markProducerActive() {
        metaLock.lock()
        producerEnded = false
        metaLock.unlock()
    }

    func markProducerEnded() {
        metaLock.lock()
        producerEnded = true
        let list = waiters
        waiters.removeAll()
        metaLock.unlock()
        for w in list { w.resume() }
    }

    func isProducerEndedOrClosed() -> Bool {
        metaLock.lock()
        defer { metaLock.unlock() }
        return isClosed || producerEnded
    }

    /// 真正无泄漏的信号等待：等待 `offset` 处出现新数据或生产者结束，绝不 double-resume。
    func waitForNewData(at offset: Int64) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            metaLock.lock()
            if isClosed || producerEnded || contiguousEndLocked(from: offset) > offset {
                metaLock.unlock()
                cont.resume()
                return
            }
            waiters.append(cont)
            metaLock.unlock()
        }
    }

    /// 返回包含 `offset` 的连续已缓存区间的结束偏移（半开）；若 `offset` 未缓存返回 `offset`。
    func contiguousCachedEnd(from offset: Int64) -> Int64 {
        metaLock.lock()
        defer { metaLock.unlock() }
        return contiguousEndLocked(from: offset)
    }

    func nextUncachedOffset(from offset: Int64) -> Int64 {
        contiguousCachedEnd(from: max(0, offset))
    }

    /// 写入原始字节到指定文件偏移；即使已满，文件尾 4MB 索引块仍允许写入。
    @discardableResult
    func write(offset: Int64, data: Data, allowOverBudget: Bool = false) -> Bool {
        guard offset >= 0, !data.isEmpty else { return false }
        let len = Int64(data.count)

        metaLock.lock()
        if isClosed || fd < 0 {
            metaLock.unlock()
            return false
        }
        if !allowOverBudget && storedBytes >= maxBytes {
            metaLock.unlock()
            return false
        }
        if isCoveredLocked(start: offset, end: offset + len) {
            metaLock.unlock()
            return true
        }
        let myFd = fd
        activeIOOps += 1
        metaLock.unlock()

        defer { finishIOOp() }

        let written: Int = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return -1 }
            var done = 0
            while done < data.count {
                let n = Darwin.pwrite(myFd, base.advanced(by: done), data.count - done, off_t(offset) + off_t(done))
                if n <= 0 {
                    if errno == EINTR { continue }
                    return -1
                }
                done += n
            }
            return done
        }

        guard written == data.count else { return false }

        metaLock.lock()
        var toWake: [CheckedContinuation<Void, Never>] = []
        if !isClosed {
            mergeIntervalLocked(start: offset, end: offset + len)
            if !waiters.isEmpty {
                toWake = waiters
                waiters.removeAll(keepingCapacity: true)
            }
        }
        metaLock.unlock()
        for w in toWake { w.resume() }
        return true
    }

    /// 从磁盘缓存读取 `[offset, offset + avail)`，最多 `maxLength` 字节；未命中返回 nil。
    func read(offset: Int64, maxLength: Int) -> Data? {
        guard offset >= 0, maxLength > 0 else { return nil }

        metaLock.lock()
        if isClosed || fd < 0 {
            metaLock.unlock()
            return nil
        }
        let segEnd = contiguousEndLocked(from: offset)
        let avail = segEnd - offset
        if avail <= 0 {
            metaLock.unlock()
            return nil
        }
        let toRead = Int(min(Int64(maxLength), avail))
        let myFd = fd
        activeIOOps += 1
        metaLock.unlock()

        defer { finishIOOp() }

        var buf = Data(count: toRead)
        let got: Int = buf.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return -1 }
            var done = 0
            while done < toRead {
                let n = Darwin.pread(myFd, base.advanced(by: done), toRead - done, off_t(offset) + off_t(done))
                if n <= 0 {
                    if n < 0 && errno == EINTR { continue }
                    break
                }
                done += n
            }
            return done
        }
        if got <= 0 { return nil }
        if got < toRead {
            buf.count = got
        }
        return buf
    }

    func close() {
        metaLock.lock()
        if isClosed {
            metaLock.unlock()
            return
        }
        isClosed = true
        producerEnded = true
        let fdToClose: Int32 = (activeIOOps == 0) ? fd : -1
        if fdToClose >= 0 { fd = -1 }
        let toWake = waiters
        waiters.removeAll()
        intervals.removeAll()
        storedBytes = 0
        metaLock.unlock()

        for w in toWake { w.resume() }
        if fdToClose >= 0 {
            Darwin.close(fdToClose)
        }
    }

    private func finishIOOp() {
        var fdToClose: Int32 = -1
        metaLock.lock()
        activeIOOps = max(0, activeIOOps - 1)
        if isClosed && activeIOOps == 0 && fd >= 0 {
            fdToClose = fd
            fd = -1
        }
        metaLock.unlock()
        if fdToClose >= 0 {
            Darwin.close(fdToClose)
        }
    }

    private func contiguousEndLocked(from offset: Int64) -> Int64 {
        for seg in intervals {
            if offset >= seg.start && offset < seg.end {
                return seg.end
            }
            if seg.start > offset {
                break
            }
        }
        return offset
    }

    private func isCoveredLocked(start: Int64, end: Int64) -> Bool {
        for seg in intervals {
            if start >= seg.start && end <= seg.end {
                return true
            }
            if seg.start > start {
                break
            }
        }
        return false
    }

    private func mergeIntervalLocked(start: Int64, end: Int64) {
        guard end > start else { return }
        var newStart = start
        var newEnd = end
        var result: [(start: Int64, end: Int64)] = []
        result.reserveCapacity(intervals.count + 1)
        var inserted = false

        for seg in intervals {
            if seg.end < newStart {
                result.append(seg)
            } else if seg.start > newEnd {
                if !inserted {
                    result.append((newStart, newEnd))
                    inserted = true
                }
                result.append(seg)
            } else {
                newStart = min(newStart, seg.start)
                newEnd = max(newEnd, seg.end)
            }
        }
        if !inserted {
            result.append((newStart, newEnd))
        }
        intervals = result
        storedBytes = intervals.reduce(0) { $0 + ($1.end - $1.start) }
    }
}

/// 唯一上游单流磁盘生产者（Single-Stream Disk Producer）：
/// - 同一部影片在任意时刻**最多只存在 1 条上游 TCP 连接**，彻底杜绝双流重叠拉取与带宽互抢；
/// - 满速将原始字节写入 `LocalStreamDiskCache`（RAM < 512KB，不拆包不解码音频），写满用户设定的 Wi-Fi 1G / 移动 150M 上限后自动断开连接并彻底休眠；
/// - 下游播放器通过 `LocalStreamProxy` 直接从 `LocalStreamDiskCache` 流式读取，实现真 `cache-on-disk` 体验。
final class SingleDiskStreamProducer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.liuguang.diskcache.producer", qos: .utility)
    private let diskCache: LocalStreamDiskCache
    private var currentBaseURL: URL
    private let headers: [String: String]
    private let refreshCallback: (@Sendable () async -> URL?)?
    private let onBytesRead: (@Sendable (Int64) -> Void)?
    private let onFirstByte: (@Sendable () -> Void)?
    private let isSessionActive: @Sendable () -> Bool

    private let lock = NSLock()
    private var cancelled = false
    private var generation: UInt64 = 0
    private var currentConn: NWConnection?
    private var runTask: Task<Void, Never>?
    private var activeRangeStart: Int64 = -1
    private var activeCursor: Int64 = -1
    private var didRefreshAuth = false
    /// 当前播放进度大致字节偏移（由播放器每秒同步），用于像 MPV `demuxer-readahead-secs=90` 一样限制前向领先，避免一口气狂下 2GB 烤热 Wi-Fi 射频
    private var playbackByteOffset: Int64 = 0
    /// 前向最大领先字节（默认按 90 秒动态估算，钳制在 96MiB~200MiB，拉满即断连让 Wi-Fi 彻底休眠；已播过数据仍全量留在 2GB 磁盘缓存内）
    private var maxAheadBytes: Int64 = 128 * 1024 * 1024

    init(
        diskCache: LocalStreamDiskCache,
        baseURL: URL,
        headers: [String: String],
        refreshCallback: (@Sendable () async -> URL?)?,
        onBytesRead: (@Sendable (Int64) -> Void)?,
        onFirstByte: (@Sendable () -> Void)?,
        isSessionActive: @escaping @Sendable () -> Bool
    ) {
        self.diskCache = diskCache
        self.currentBaseURL = baseURL
        self.headers = headers
        self.refreshCallback = refreshCallback
        self.onBytesRead = onBytesRead
        self.onFirstByte = onFirstByte
        self.isSessionActive = isSessionActive
    }

    func updatePlaybackProgress(fraction: Double, durationSec: Double) {
        guard let total = diskCache.currentTotalLength(), total > 0 else { return }
        let clampedFrac = min(max(fraction, 0.0), 1.0)
        let curByte = Int64(Double(total) * clampedFrac)
        let dynamicAhead: Int64 = {
            if durationSec > 30.0 {
                let bytesPerSec = Double(total) / durationSec
                let ninetySec = Int64(bytesPerSec * 90.0)
                return min(max(ninetySec, 96 * 1024 * 1024), 200 * 1024 * 1024)
            }
            return 128 * 1024 * 1024
        }()
        var shouldResumeFrom: Int64? = nil
        lock.lock()
        playbackByteOffset = curByte
        maxAheadBytes = min(dynamicAhead, diskCache.maxBytes)
        let aheadCap = maxAheadBytes
        let isIdle = (runTask == nil && !cancelled)
        lock.unlock()

        // 若此前因前向领先 90s 休眠了，现在领先降到 45s（50%）以下则自动唤醒补拉一波
        if isIdle && !diskCache.isFull() {
            let cachedEnd = diskCache.contiguousCachedEnd(from: curByte)
            if cachedEnd < total && (cachedEnd - curByte) < (aheadCap / 2) {
                shouldResumeFrom = cachedEnd
            }
        }
        if let resumeOff = shouldResumeFrom {
            ensureStreaming(from: resumeOff)
        }
    }

    /// 确保唯一上游流正在覆盖 `offset`（或马上会拉到 `offset`）：
    /// - 若当前已有活跃流且正在 `offset` 附近（向前 8MB 内）推进，复用原流绝不重建；
    /// - 若用户大幅拖动到新区间且未命中磁盘缓存，立刻取消旧流并切到新偏移续拉（保留旧磁盘数据不清空）。
    func ensureStreaming(from offset: Int64, forceAdvanceWindow: Bool = false) {
        let nextUncached = diskCache.nextUncachedOffset(from: max(0, offset))
        if let total = diskCache.currentTotalLength(), nextUncached >= total {
            return
        }
        if diskCache.isFull() {
            return
        }

        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        if forceAdvanceWindow && offset > playbackByteOffset {
            playbackByteOffset = offset
        }
        // 已满足前向 90 秒领先水位：直接休眠不建连，省电降发热
        let aheadTarget = max(playbackByteOffset, max(0, offset)) + maxAheadBytes
        if !forceAdvanceWindow && nextUncached >= aheadTarget {
            lock.unlock()
            return
        }
        // 已有活跃流正在覆盖或很快覆盖该位置：直接复用，绝不开第二条连接！
        if runTask != nil && activeCursor >= 0 && nextUncached >= activeRangeStart && nextUncached <= activeCursor + 8 * 1024 * 1024 {
            lock.unlock()
            return
        }

        generation &+= 1
        let myGen = generation
        activeRangeStart = nextUncached
        activeCursor = nextUncached
        let oldTask = runTask
        let oldConn = currentConn
        currentConn = nil
        diskCache.markProducerActive()

        let task = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.produceLoop(startOffset: nextUncached, myGen: myGen)
            var shouldMarkEnded = false
            self.lock.lock()
            if self.generation == myGen {
                self.runTask = nil
                shouldMarkEnded = true
            }
            self.lock.unlock()
            if shouldMarkEnded {
                self.diskCache.markProducerEnded()
            }
        }
        runTask = task
        lock.unlock()

        oldTask?.cancel()
        oldConn?.stateUpdateHandler = nil
        oldConn?.cancel()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        generation &+= 1
        let task = runTask
        runTask = nil
        let conn = currentConn
        currentConn = nil
        lock.unlock()
        task?.cancel()
        conn?.stateUpdateHandler = nil
        conn?.cancel()
        diskCache.markProducerEnded()
    }

    private func isStillValid(gen: UInt64) -> Bool {
        lock.lock()
        let ok = !cancelled && generation == gen
        lock.unlock()
        return ok && !Task.isCancelled && isSessionActive() && !diskCache.isFull()
    }

    private func setConn(_ conn: NWConnection?, gen: UInt64) {
        lock.lock()
        let valid = !cancelled && generation == gen
        let old = currentConn
        currentConn = valid ? conn : nil
        lock.unlock()
        if old !== conn {
            old?.stateUpdateHandler = nil
            old?.cancel()
        }
        if !valid {
            conn?.stateUpdateHandler = nil
            conn?.cancel()
        }
    }

    private func produceLoop(startOffset: Int64, myGen: UInt64) async {
        var cursor = diskCache.nextUncachedOffset(from: startOffset)
        var attempts = 0
        var notifiedFirstByte = false

        while isStillValid(gen: myGen) && attempts < 4 {
            attempts += 1
            if let total = diskCache.currentTotalLength(), cursor >= total {
                break
            }
            let remainingBudget = diskCache.maxBytes - diskCache.currentStoredBytes()
            if remainingBudget <= 0 { break }

            let baseURL: URL = {
                lock.lock()
                defer { lock.unlock() }
                return currentBaseURL
            }()
            var targetURL = PlaybackPrewarmer.shared.redirectCache.get(key: baseURL.absoluteString)?.finalURL ?? baseURL
            var redirectCount = 0

            redirectLoop: while redirectCount <= 5 && isStillValid(gen: myGen) {
                guard let scheme = targetURL.scheme?.lowercased(),
                      (scheme == "https" || scheme == "http"),
                      let host = targetURL.host, !host.isEmpty else {
                    break redirectLoop
                }
                let isHttps = (scheme == "https")
                let defaultPort = isHttps ? 443 : 80
                let portVal = targetURL.port ?? defaultPort
                guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: portVal)) else { break redirectLoop }

                let tcpOptions = NWProtocolTCP.Options()
                tcpOptions.noDelay = true
                tcpOptions.enableKeepalive = true
                tcpOptions.connectionTimeout = 8
                let params: NWParameters
                if isHttps {
                    let tls = NWProtocolTLS.Options()
                    sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
                    sec_protocol_options_set_tls_resumption_enabled(tls.securityProtocolOptions, true)
                    sec_protocol_options_set_tls_tickets_enabled(tls.securityProtocolOptions, true)
                    params = NWParameters(tls: tls, tcp: tcpOptions)
                } else {
                    params = NWParameters(tls: nil, tcp: tcpOptions)
                }

                let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
                setConn(conn, gen: myGen)
                guard await waitReady(conn: conn, timeoutSec: 8.0) else {
                    setConn(nil, gen: myGen)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    break redirectLoop
                }

                let reqEnd: Int64 = {
                    lock.lock()
                    let aheadLimit = max(playbackByteOffset, startOffset) + maxAheadBytes
                    lock.unlock()
                    let budgetEnd = min(cursor + remainingBudget - 1, aheadLimit - 1)
                    if let total = diskCache.currentTotalLength() {
                        return min(budgetEnd, total - 1)
                    }
                    return budgetEnd
                }()
                guard reqEnd >= cursor else {
                    setConn(nil, gen: myGen)
                    return
                }

                let comps = URLComponents(url: targetURL, resolvingAgainstBaseURL: true)
                let rawPath = (comps?.percentEncodedPath.isEmpty == false) ? comps!.percentEncodedPath : "/"
                let reqTarget = (comps?.percentEncodedQuery?.isEmpty == false) ? "\(rawPath)?\(comps!.percentEncodedQuery!)" : rawPath
                let hostHeader = (portVal == defaultPort) ? host : "\(host):\(portVal)"
                var req = "GET \(reqTarget) HTTP/1.1\r\n"
                req += "Host: \(hostHeader)\r\n"
                req += "User-Agent: LiuguangPlayer/1.0\r\n"
                req += "Accept: */*\r\n"
                req += "Accept-Encoding: identity\r\n"
                req += "Range: bytes=\(cursor)-\(reqEnd)\r\n"
                let sameHost = (baseURL.host?.lowercased() == host.lowercased())
                for (k, v) in headers {
                    let lk = k.lowercased()
                    if lk == "host" || lk == "range" || lk == "accept-encoding" || lk == "connection" || lk == "user-agent" { continue }
                    if !sameHost && (lk == "x-emby-authorization" || lk == "authorization") { continue }
                    req += "\(k): \(v)\r\n"
                }
                req += "Connection: close\r\n\r\n"

                guard await sendAll(Data(req.utf8), on: conn) else {
                    setConn(nil, gen: myGen)
                    break redirectLoop
                }
                guard let (status, hdrs, leftover) = await readHeaders(on: conn) else {
                    setConn(nil, gen: myGen)
                    break redirectLoop
                }

                if [301, 302, 303, 307, 308].contains(status),
                   let loc = hdrs["location"], !loc.isEmpty,
                   let nextURL = URL(string: loc, relativeTo: targetURL)?.absoluteURL {
                    setConn(nil, gen: myGen)
                    targetURL = nextURL
                    redirectCount += 1
                    continue redirectLoop
                }

                if [401, 403, 410].contains(status) {
                    setConn(nil, gen: myGen)
                    PlaybackPrewarmer.shared.redirectCache.invalidate(key: baseURL.absoluteString)
                    let shouldRefresh: Bool = {
                        lock.lock()
                        defer { lock.unlock() }
                        if didRefreshAuth { return false }
                        didRefreshAuth = true
                        return true
                    }()
                    if shouldRefresh, let refresh = refreshCallback, let newURL = await refresh() {
                        lock.lock()
                        currentBaseURL = newURL
                        lock.unlock()
                        break redirectLoop
                    }
                    return
                }

                guard status == 206 || (status == 200 && cursor == 0) else {
                    setConn(nil, gen: myGen)
                    return
                }

                var parsedTotal: Int64? = nil
                if let cr = hdrs["content-range"], let slash = cr.lastIndex(of: "/"),
                   let t = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)), t > 0 {
                    parsedTotal = t
                    diskCache.updateTotalLength(t)
                } else if status == 200, let cl = hdrs["content-length"], let t = Int64(cl), t > 0 {
                    parsedTotal = t
                    diskCache.updateTotalLength(t)
                }
                PlaybackPrewarmer.shared.redirectCache.put(
                    key: baseURL.absoluteString,
                    entry: PrewarmedRedirectEntry(
                        finalURL: targetURL,
                        totalLength: parsedTotal,
                        etag: hdrs["etag"],
                        lastModified: hdrs["last-modified"],
                        cachedAt: Date()
                    )
                )

                var writeOffset = cursor
                var batchReported: Int64 = 0
                if !leftover.isEmpty {
                    let want = Int(min(Int64(leftover.count), reqEnd - writeOffset + 1))
                    if want > 0 {
                        let slice = want < leftover.count ? leftover.prefix(want) : leftover
                        if diskCache.write(offset: writeOffset, data: slice) {
                            writeOffset += Int64(slice.count)
                            batchReported += Int64(slice.count)
                            lock.lock()
                            if generation == myGen { activeCursor = writeOffset }
                            lock.unlock()
                            if !notifiedFirstByte {
                                notifiedFirstByte = true
                                onFirstByte?()
                            }
                        }
                    }
                }

                while isStillValid(gen: myGen) && writeOffset <= reqEnd {
                    guard let (chunk, isComplete) = await recvOnce(on: conn, maxLen: 262_144) else {
                        break
                    }
                    if let chunk, !chunk.isEmpty {
                        let want = Int(min(Int64(chunk.count), reqEnd - writeOffset + 1))
                        if want > 0 {
                            let slice = want < chunk.count ? chunk.prefix(want) : chunk
                            if !diskCache.write(offset: writeOffset, data: slice) {
                                break
                            }
                            writeOffset += Int64(slice.count)
                            batchReported += Int64(slice.count)
                            lock.lock()
                            if generation == myGen { activeCursor = writeOffset }
                            lock.unlock()
                            if !notifiedFirstByte {
                                notifiedFirstByte = true
                                onFirstByte?()
                            }
                            if batchReported >= 256 * 1024 {
                                onBytesRead?(batchReported)
                                batchReported = 0
                            }
                        }
                    }
                    if isComplete { break }
                }

                if batchReported > 0 {
                    onBytesRead?(batchReported)
                }
                setConn(nil, gen: myGen)
                cursor = diskCache.nextUncachedOffset(from: writeOffset)
                if diskCache.isFull() { return }
                if let total = diskCache.currentTotalLength(), cursor >= total { return }
                break redirectLoop
            }
        }
        setConn(nil, gen: myGen)
    }

    private func waitReady(conn: NWConnection, timeoutSec: TimeInterval) async -> Bool {
        await withCheckedContinuation { cont in
            let rLock = NSLock()
            var done = false
            let finish: (Bool) -> Void = { ok in
                rLock.lock()
                let go = !done
                done = true
                rLock.unlock()
                guard go else { return }
                conn.stateUpdateHandler = nil
                if !ok { conn.cancel() }
                cont.resume(returning: ok)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(true)
                case .failed, .cancelled: finish(false)
                default: break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeoutSec) { finish(false) }
        }
    }

    private func sendAll(_ data: Data, on conn: NWConnection) async -> Bool {
        await withCheckedContinuation { cont in
            conn.send(content: data, completion: .contentProcessed { err in
                cont.resume(returning: err == nil)
            })
        }
    }

    private func recvOnce(on conn: NWConnection, maxLen: Int) async -> (Data?, Bool)? {
        await withCheckedContinuation { cont in
            conn.receive(minimumIncompleteLength: 1, maximumLength: maxLen) { data, _, isComplete, err in
                if err != nil { cont.resume(returning: nil) } else { cont.resume(returning: (data, isComplete)) }
            }
        }
    }

    private func readHeaders(on conn: NWConnection) async -> (Int, [String: String], Data)? {
        let delimiter = Data("\r\n\r\n".utf8)
        var acc = Data()
        while acc.count <= 65_536 {
            guard let (chunk, isComplete) = await recvOnce(on: conn, maxLen: 65_536) else { return nil }
            if let chunk, !chunk.isEmpty {
                acc.append(chunk)
                if let range = acc.range(of: delimiter) {
                    let hData = acc[..<range.lowerBound]
                    let leftover = Data(acc[range.upperBound...])
                    guard let hStr = String(data: hData, encoding: .utf8) ?? String(data: hData, encoding: .isoLatin1) else {
                        return nil
                    }
                    let lines = hStr.components(separatedBy: "\r\n")
                    guard let first = lines.first else { return nil }
                    let parts = first.split(separator: " ")
                    guard parts.count >= 2, let code = Int(parts[1]) else { return nil }
                    var map: [String: String] = [:]
                    for line in lines.dropFirst() {
                        if let colon = line.firstIndex(of: ":") {
                            let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                            let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                            if !k.isEmpty { map[k] = v }
                        }
                    }
                    return (code, map, leftover)
                }
            }
            if isComplete { return nil }
        }
        return nil
    }
}
