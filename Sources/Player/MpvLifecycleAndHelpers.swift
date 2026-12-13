import Foundation
import Libmpv

/// 线程安全整数计数器（用于 mpvQueue 统计 vo swapchain/resize 重建次数）。
final class ThreadSafeIntCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Int = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }

    func increment() {
        lock.lock()
        _value += 1
        lock.unlock()
    }
}

/// 全局存活 libmpv 实例计数器（线程安全，用于验证退出播放页后无后台拉流泄漏）。
enum MpvLifecycleTracker {
    private static let lock = NSLock()
    private static var count: Int = 0

    static var activeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    static func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    static func decrement() {
        lock.lock()
        count = max(0, count - 1)
        lock.unlock()
    }

    /// 供单元测试验证：创建 mpv、在后台线程跑 mpv_wait_event、发 quit、同一线程 mpv_terminate_destroy 后 activeCount 归零。
    static func testQuitLifecycleRoundTrip() -> Bool {
        guard let handle = mpv_create() else { return false }
        increment()
        guard mpv_initialize(handle) >= 0 else {
            mpv_terminate_destroy(handle)
            decrement()
            return false
        }
        let sem = DispatchSemaphore(value: 0)
        let q = DispatchQueue(label: "com.liuguang.player.mpv.testquit")
        q.async {
            while true {
                guard let ev = mpv_wait_event(handle, 0.25) else { continue }
                if ev.pointee.event_id == MPV_EVENT_SHUTDOWN {
                    break
                }
            }
            mpv_terminate_destroy(handle)
            decrement()
            sem.signal()
        }
        var cArgs: [UnsafeMutablePointer<CChar>?] = [strdup("quit"), nil]
        cArgs.withUnsafeMutableBufferPointer { buf in
            let ptr = UnsafeMutableRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
            _ = mpv_command_async(handle, 0, ptr)
        }
        if let p = cArgs[0] { free(p) }
        mpv_wakeup(handle)
        return sem.wait(timeout: .now() + 3.0) == .success
    }
}

/// 通过 MPV_FORMAT_NODE_ARRAY 原样设置/读取 http-header-fields，避免头值里的逗号（如 Device="iPhone17,1"）被 mpv 拆分成多行。
enum MpvHeaderPropertyHelper {
    @discardableResult
    static func setSingleHttpHeader(_ handle: OpaquePointer, headerLine: String) -> Int32 {
        headerLine.withCString { cStr in
            var item = mpv_node()
            item.format = MPV_FORMAT_STRING
            item.u.string = UnsafeMutablePointer(mutating: cStr)

            return withUnsafeMutablePointer(to: &item) { itemPtr in
                var list = mpv_node_list()
                list.num = 1
                list.values = itemPtr
                list.keys = nil

                return withUnsafeMutablePointer(to: &list) { listPtr in
                    var root = mpv_node()
                    root.format = MPV_FORMAT_NODE_ARRAY
                    root.u.list = listPtr
                    return mpv_set_property(handle, "http-header-fields", MPV_FORMAT_NODE, &root)
                }
            }
        }
    }

    static func readHttpHeaders(_ handle: OpaquePointer) -> [String] {
        var node = mpv_node()
        guard mpv_get_property(handle, "http-header-fields", MPV_FORMAT_NODE, &node) >= 0 else {
            return []
        }
        defer { mpv_free_node_contents(&node) }
        guard node.format == MPV_FORMAT_NODE_ARRAY, let listPtr = node.u.list else {
            return []
        }
        let count = Int(listPtr.pointee.num)
        guard count > 0, let values = listPtr.pointee.values else { return [] }
        var result: [String] = []
        for i in 0..<count {
            let elem = values[i]
            if elem.format == MPV_FORMAT_STRING, let cStr = elem.u.string {
                result.append(String(cString: cStr))
            }
        }
        return result
    }

    /// 供单元测试验证：创建真实 libmpv 实例设置单条含逗号 HTTP 头再读回数组。
    static func testRoundTripSingleHttpHeader(_ headerLine: String) -> [String]? {
        guard let handle = mpv_create() else { return nil }
        defer { mpv_terminate_destroy(handle) }
        guard mpv_initialize(handle) >= 0 else { return nil }
        guard setSingleHttpHeader(handle, headerLine: headerLine) >= 0 else { return nil }
        return readHttpHeaders(handle)
    }
}
