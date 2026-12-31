import Darwin
import Foundation
import Network

/// 基于 POSIX `pread` / `pwrite` 的会话级磁盘稀疏缓存（`cache-on-disk`）：
/// - 专为原生直出内核实现真正的 `Wi-Fi 1G / 移动 150M` 大缓存，同时保持 RAM 占用接近 0、不提前软解音频、不引起发热；
/// - 区间表记录所有已落盘字节范围，支持双击快进/后退/拖动零网络重连秒读；
/// - 会话结束或 App 重启时自动 `unlink` 清理临时文件，不残留磁盘占用。
final class LocalStreamDiskCache: @unchecked Sendable {
    let itemId: String
    let maxBytes: Int64
    private let fileURL: URL

    private let metaLock = NSLock()
    private var fd: Int32 = -1
    private var isClosed = false
    private var activeIOOps = 0
    private var totalLength: Int64?
    /// 有序且互不重叠的已落盘半开区间 `[start, end)`
    private var intervals: [(start: Int64, end: Int64)] = []
    private var storedBytes: Int64 = 0

    static func cacheDirectoryURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("lg_stream_disk_cache", isDirectory: true)
    }

    /// 清理所有残留磁盘缓存文件（退出播放或启动时异步调用）。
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
        // 立刻 unlink：文件描述符打开期间可正常 pread/pwrite，进程崩溃或关闭 fd 后操作系统自动回收磁盘空间，永不残留垃圾文件
        url.path.withCString { _ = Darwin.unlink($0) }

        self.itemId = itemId
        self.maxBytes = maxBytes
        self.fileURL = url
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

    /// 返回包含 `offset` 的连续已缓存区间的结束偏移（半开）；若 `offset` 未缓存返回 `offset`。
    func contiguousCachedEnd(from offset: Int64) -> Int64 {
        metaLock.lock()
        defer { metaLock.unlock() }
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

    /// 返回从 `offset` 起下一个尚未缓存的起始字节（供后台预拉器续拉）。
    func nextUncachedOffset(from offset: Int64) -> Int64 {
        contiguousCachedEnd(from: max(0, offset))
    }

    /// 写入原始字节到指定文件偏移（超上限或已关闭则静默跳过）。
    @discardableResult
    func write(offset: Int64, data: Data) -> Bool {
        guard offset >= 0, !data.isEmpty else { return false }
        let len = Int64(data.count)

        metaLock.lock()
        if isClosed || fd < 0 || storedBytes >= maxBytes {
            metaLock.unlock()
            return false
        }
        // 若该区间已完全覆盖，直接跳过磁盘写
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
        if !isClosed {
            mergeIntervalLocked(start: offset, end: offset + len)
        }
        metaLock.unlock()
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
        let fdToClose: Int32 = (activeIOOps == 0) ? fd : -1
        if fdToClose >= 0 { fd = -1 }
        intervals.removeAll()
        storedBytes = 0
        metaLock.unlock()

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

/// 低优先级磁盘缓存后台预拉器（仅在开启“最大缓存”时启动）：
/// - 直接用原生 HTTP/1.1 `NWConnection` 把原始字节写入 `LocalStreamDiskCache`（不拆包、不解码、RAM < 512KB）；
/// - 延迟 2.5 秒启动避免与首帧抢带宽，拉满用户设定的 Wi-Fi 1G / 移动 150M 上限后自动断开连接并彻底休眠。
final class DiskCachePrefetcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.liuguang.diskcache.prefetch", qos: .utility)
    private let diskCache: LocalStreamDiskCache
    private let baseURL: URL
    private let headers: [String: String]
    private let onBytesRead: (@Sendable (Int64) -> Void)?
    private let isSessionActive: @Sendable () -> Bool

    private let lock = NSLock()
    private var cancelled = false
    private var currentConn: NWConnection?
    private var runTask: Task<Void, Never>?
    private var activeAnchorOffset: Int64 = -1

    init(
        diskCache: LocalStreamDiskCache,
        baseURL: URL,
        headers: [String: String],
        onBytesRead: (@Sendable (Int64) -> Void)?,
        isSessionActive: @escaping @Sendable () -> Bool
    ) {
        self.diskCache = diskCache
        self.baseURL = baseURL
        self.headers = headers
        self.onBytesRead = onBytesRead
        self.isSessionActive = isSessionActive
    }

    func start(fromOffset: Int64, delaySec: Double = 2.5) {
        let clampedStart = max(0, fromOffset)
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        // 已有活跃预拉且目标偏移在 4MB 内时，不打断正在进行的磁盘预拉连接
        if runTask != nil && activeAnchorOffset >= 0 && abs(clampedStart - activeAnchorOffset) < 4 * 1024 * 1024 {
            lock.unlock()
            return
        }
        activeAnchorOffset = clampedStart
        runTask?.cancel()
        let oldConn = currentConn
        currentConn = nil
        let task = Task.detached(priority: .utility) { [weak self] in
            if delaySec > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            await self.prefetchLoop(initialOffset: clampedStart)
            self.lock.lock()
            self.runTask = nil
            self.lock.unlock()
        }
        runTask = task
        lock.unlock()
        oldConn?.cancel()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = runTask
        runTask = nil
        let conn = currentConn
        currentConn = nil
        lock.unlock()
        task?.cancel()
        conn?.stateUpdateHandler = nil
        conn?.cancel()
    }

    private func isCancelledOrInactive() -> Bool {
        lock.lock()
        let c = cancelled
        lock.unlock()
        return c || Task.isCancelled || !isSessionActive() || diskCache.isFull()
    }

    private func setConn(_ conn: NWConnection?) {
        lock.lock()
        let old = currentConn
        let stop = cancelled
        currentConn = stop ? nil : conn
        lock.unlock()
        if old !== conn {
            old?.stateUpdateHandler = nil
            old?.cancel()
        }
        if stop {
            conn?.stateUpdateHandler = nil
            conn?.cancel()
        }
    }

    private func prefetchLoop(initialOffset: Int64) async {
        var cursor = diskCache.nextUncachedOffset(from: initialOffset)
        var attempts = 0
        while !isCancelledOrInactive() && attempts < 3 {
            attempts += 1
            if let total = diskCache.currentTotalLength(), cursor >= total {
                break
            }
            let remainingBudget = diskCache.maxBytes - diskCache.currentStoredBytes()
            if remainingBudget <= 0 { break }

            let targetURL = PlaybackPrewarmer.shared.redirectCache.get(key: baseURL.absoluteString)?.finalURL ?? baseURL
            guard let scheme = targetURL.scheme?.lowercased(),
                  (scheme == "https" || scheme == "http"),
                  let host = targetURL.host, !host.isEmpty else {
                break
            }
            let isHttps = (scheme == "https")
            let defaultPort = isHttps ? 443 : 80
            let portVal = targetURL.port ?? defaultPort
            guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: portVal)) else { break }

            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.noDelay = true
            tcpOptions.connectionTimeout = 8
            let params: NWParameters
            if isHttps {
                let tls = NWProtocolTLS.Options()
                sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
                sec_protocol_options_set_tls_resumption_enabled(tls.securityProtocolOptions, true)
                params = NWParameters(tls: tls, tcp: tcpOptions)
            } else {
                params = NWParameters(tls: nil, tcp: tcpOptions)
            }

            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            setConn(conn)
            guard await waitReady(conn: conn, timeoutSec: 8.0) else {
                setConn(nil)
                try? await Task.sleep(nanoseconds: 800_000_000)
                continue
            }

            let reqEnd: Int64 = {
                let desiredEnd = cursor + remainingBudget - 1
                if let total = diskCache.currentTotalLength() {
                    return min(desiredEnd, total - 1)
                }
                return desiredEnd
            }()
            guard reqEnd >= cursor else {
                setConn(nil)
                break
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
                setConn(nil)
                continue
            }
            guard let (status, hdrs, leftover) = await readHeaders(on: conn) else {
                setConn(nil)
                continue
            }
            guard status == 206 || (status == 200 && cursor == 0) else {
                setConn(nil)
                break
            }
            if let cr = hdrs["content-range"], let slash = cr.lastIndex(of: "/"),
               let total = Int64(cr[cr.index(after: slash)...].trimmingCharacters(in: .whitespaces)), total > 0 {
                diskCache.updateTotalLength(total)
            }

            var writeOffset = cursor
            var batchReported: Int64 = 0
            if !leftover.isEmpty {
                let want = Int(min(Int64(leftover.count), reqEnd - writeOffset + 1))
                if want > 0 {
                    let slice = want < leftover.count ? leftover.prefix(want) : leftover
                    if diskCache.write(offset: writeOffset, data: slice) {
                        writeOffset += Int64(slice.count)
                        batchReported += Int64(slice.count)
                    }
                }
            }

            while !isCancelledOrInactive() && writeOffset <= reqEnd {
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
                        if batchReported >= 1 * 1024 * 1024 {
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
            setConn(nil)
            cursor = diskCache.nextUncachedOffset(from: writeOffset)
            if diskCache.isFull() { break }
        }
        setConn(nil)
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
            let rLock = NSLock()
            var done = false
            let finish: ((Data?, Bool)?) -> Void = { val in
                rLock.lock()
                let go = !done
                done = true
                rLock.unlock()
                guard go else { return }
                cont.resume(returning: val)
            }
            conn.receive(minimumIncompleteLength: 1, maximumLength: maxLen) { data, _, isComplete, err in
                if err != nil { finish(nil) } else { finish((data, isComplete)) }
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
