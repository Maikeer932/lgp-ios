import Foundation

/// One bounded window per MP4 playback session. Only observes reads already issued by mpv.
final class MP4IndexCache: @unchecked Sendable {
    private static let tailRegion: Int64 = 32 * 1024 * 1024
    private static let capacity = 4 * 1024 * 1024
    private let lock = NSLock()
    private var current: Capture?
    private var bytes = Data()

    final class Capture: @unchecked Sendable {
        private weak var cache: MP4IndexCache?
        fileprivate let start: Int64
        fileprivate let total: Int64
        fileprivate let limit: Int

        fileprivate init(cache: MP4IndexCache, start: Int64, total: Int64, limit: Int) {
            self.cache = cache
            self.start = start
            self.total = total
            self.limit = limit
        }

        // Called in wire order including the bytes read alongside the HTTP headers.
        func append(_ chunk: Data) {
            cache?.append(chunk, from: self)
        }
    }

    /// The HTTP relay supplies lowercased header keys. Never infer offsets from a 200 response.
    func capture(start: Int64, end: Int64?, total: Int64?, status: Int, headers: [String: String]) -> Capture? {
        guard let total, total > Self.tailRegion, start > 0, start < total,
              total - start <= Self.tailRegion, status == 206,
              headers["transfer-encoding"] == nil,
              (headers["content-encoding"] ?? "identity").lowercased() == "identity" else { return nil }
        let last = min(end ?? (total - 1), total - 1)
        guard last >= start, headers["content-range"] == "bytes \(start)-\(last)/\(total)",
              headers["content-length"] == String(last - start + 1) else { return nil }

        let writer = Capture(cache: self, start: start, total: total,
                             limit: min(Self.capacity, Int(last - start + 1)))
        lock.lock()
        defer { lock.unlock() }
        current = writer
        bytes.removeAll(keepingCapacity: true)
        return writer
    }

    private func append(_ chunk: Data, from writer: Capture) {
        lock.lock()
        defer { lock.unlock() }
        guard current === writer, bytes.count < writer.limit else { return }
        bytes.append(chunk.prefix(writer.limit - bytes.count))
    }

    func read(start: Int64, end: Int64, total: Int64) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let current, current.total == total, start >= current.start, end >= start,
              end - current.start < Int64(bytes.count) else { return nil }
        return bytes.subdata(in: Int(start - current.start)..<Int(end - current.start + 1))
    }
}
