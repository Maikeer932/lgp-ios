import CoreMedia
import Darwin
import Foundation
import UIKit
import VideoToolbox

// MARK: - 物理内存读取（task_vm_info.phys_footprint）

enum LgMemoryMetrics {
    static func currentPhysFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride
        )
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return -1 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }
}

// MARK: - VideoToolbox VP9 硬解探测（进程级单次注册）

enum LgVideoToolboxProbe {
    private static let lock = NSLock()
    private static var prepared = false
    private(set) static var vp9HardwareSupported: Bool = false
    private(set) static var supplementalDecoderRegistered: Bool = false
    private(set) static var ffmpegHasVp9VtSymbol: Bool = false

    static func prepareOnce() {
        lock.lock()
        defer { lock.unlock() }
        guard !prepared else { return }
        prepared = true

        // 通过 dlsym 安全调用 iOS 17+ VTRegisterSupplementalVideoDecoderIfAvailable（兼容 iOS 16 部署目标）
        typealias RegisterFn = @convention(c) (CMVideoCodecType) -> Void
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        if let sym = dlsym(rtldDefault, "VTRegisterSupplementalVideoDecoderIfAvailable") {
            let fn = unsafeBitCast(sym, to: RegisterFn.self)
            fn(kCMVideoCodecType_VP9)
            supplementalDecoderRegistered = true
        }
        vp9HardwareSupported = VTIsHardwareDecodeSupported(kCMVideoCodecType_VP9)
        ffmpegHasVp9VtSymbol = (dlsym(rtldDefault, "ff_vp9_videotoolbox_hwaccel") != nil)
    }
}

// MARK: - 闪退与 Jetsam 内存心跳记录（Library/Caches/last_crash.txt & last_session.txt）

private var lgCrashFilePathC: UnsafeMutablePointer<CChar>? = nil
private let lgSignalFrameCapacity: Int32 = 64
private let lgSignalFrames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: Int(lgSignalFrameCapacity))
private let lgBreadcrumbCapacity = 256
private let lgBreadcrumbBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: lgBreadcrumbCapacity)
private var lgBreadcrumbLen: Int = 0

private func lgWriteLiteral(_ fd: Int32, _ text: StaticString) {
    text.withUTF8Buffer { buf in
        if let base = buf.baseAddress {
            _ = write(fd, base, buf.count)
        }
    }
}

private func lgWriteInt(_ fd: Int32, _ value: Int32) {
    var v = value
    var buf: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    var idx = 11
    let neg = v < 0
    if neg { v = -v }
    withUnsafeMutableBytes(of: &buf) { raw in
        if v == 0 {
            raw[idx] = 48
            idx -= 1
        } else {
            while v > 0 && idx >= 1 {
                raw[idx] = UInt8(48 + (v % 10))
                v /= 10
                idx -= 1
            }
        }
        if neg && idx >= 0 {
            raw[idx] = 45
            idx -= 1
        }
        let start = idx + 1
        let len = 12 - start
        if let base = raw.baseAddress {
            _ = write(fd, base.advanced(by: start), len)
        }
    }
}

private func lgSignalHandler(_ sig: Int32) {
    if let path = lgCrashFilePathC {
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        if fd >= 0 {
            lgWriteLiteral(fd, "type=Signal\nsignal=")
            lgWriteInt(fd, sig)
            let bLen = lgBreadcrumbLen
            if bLen > 0 && bLen < lgBreadcrumbCapacity {
                lgWriteLiteral(fd, "\nbreadcrumb=")
                _ = write(fd, lgBreadcrumbBuf, bLen)
            }
            lgWriteLiteral(fd, "\nstack:\n")
            let count = backtrace(lgSignalFrames, lgSignalFrameCapacity)
            if count > 0 {
                backtrace_symbols_fd(lgSignalFrames, count, fd)
            }
            close(fd)
        }
    }
    signal(sig, SIG_DFL)
    raise(sig)
}

private func lgUncaughtExceptionHandler(_ exception: NSException) {
    guard let pathPtr = lgCrashFilePathC else { return }
    let path = String(cString: pathPtr)
    let symbols = exception.callStackSymbols.prefix(20).joined(separator: "\n")
    let text = """
    type=NSException
    name=\(exception.name.rawValue)
    reason=\(exception.reason ?? "none")
    time=\(ISO8601DateFormatter().string(from: Date()))
    stack:
    \(symbols)
    """
    try? text.write(toFile: path, atomically: true, encoding: .utf8)
}

@MainActor
final class LgCrashAndSessionMonitor: ObservableObject {
    static let shared = LgCrashAndSessionMonitor()

    @Published var pendingReportText: String? = nil

    private var started = false
    private var uploadedPendingReport = false
    private var heartbeatTimer: Timer? = nil
    private var currentPageProvider: (() -> String)? = nil
    private var observers: [NSObjectProtocol] = []

    private var cachesDirURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }

    private var crashFileURL: URL {
        cachesDirURL.appendingPathComponent("last_crash.txt")
    }

    private var sessionFileURL: URL {
        cachesDirURL.appendingPathComponent("last_session.txt")
    }

    private init() {}

    func installIfNeeded(suppressAlert: Bool) {
        guard !started else { return }
        started = true

        // 1. 准备 C 字符串路径供信号处理器使用
        let crashPath = crashFileURL.path
        if lgCrashFilePathC == nil {
            lgCrashFilePathC = strdup(crashPath)
        }

        // 2. 启动先检查上次遗留的闪退或非正常退出记录（在覆盖 last_session.txt 之前）
        if !suppressAlert {
            loadPendingReportIfAny()
        }

        // 3. 屏蔽 SIGPIPE（防止本地代理/ffmpeg socket 断连直接杀进程），并注册未捕获异常与常见致命信号处理器
        signal(SIGPIPE, SIG_IGN)
        NSSetUncaughtExceptionHandler(lgUncaughtExceptionHandler)
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
            signal(sig, lgSignalHandler)
        }

        // 4. 立即写一次当前会话心跳，并每 5 秒刷新一次
        writeSessionSnapshot(clean: false)
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.writeSessionSnapshot(clean: false)
            }
        }

        // 5. 监听进入后台 / 正常退出 / 返回前台
        let nc = NotificationCenter.default
        observers.append(
            nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.writeSessionSnapshot(clean: true)
                }
            }
        )
        observers.append(
            nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.writeSessionSnapshot(clean: true)
                }
            }
        )
        observers.append(
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.writeSessionSnapshot(clean: false)
                }
            }
        )
    }

    static func recordBreadcrumb(_ text: String) {
        let bytes = Array(text.utf8.prefix(lgBreadcrumbCapacity - 1))
        for i in 0..<bytes.count {
            lgBreadcrumbBuf[i] = bytes[i]
        }
        lgBreadcrumbBuf[bytes.count] = 0
        lgBreadcrumbLen = bytes.count
    }

    func setPageProvider(_ provider: @escaping () -> String) {
        currentPageProvider = provider
    }

    func uploadPendingReportIfNeeded(sessionStore: SessionStore) {
        guard !uploadedPendingReport, let report = pendingReportText, !report.isEmpty else { return }
        guard let token = sessionStore.getGallerySession()?.accessToken, !token.isEmpty else { return }
        uploadedPendingReport = true
        let isForcedExit = report.hasPrefix("上次可能是被系统强制关闭的")
        let deviceStr = "\(SessionStore.resolveHardwareModelIdentifier()) (iOS \(UIDevice.current.systemVersion))"
        let firstLine = report.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? report
        let payload = PlaybackErrorReporter.CrashPayload(
            appVersion: sessionStore.appVersion,
            versionCode: Int(sessionStore.appBuildCode) ?? 0,
            androidSdk: 0,
            deviceModel: deviceStr,
            activity: "crash_monitor",
            exceptionClass: isForcedExit ? "IOSForcedExit" : "IOSAppCrash",
            message: String(firstLine.prefix(280)),
            stack: String(report.prefix(12000))
        )
        PlaybackErrorReporter.shared.uploadAsync(
            payload: payload,
            galleryToken: token,
            appBuildCode: sessionStore.appBuildCode
        )
    }

    private func loadPendingReportIfAny() {
        let fm = FileManager.default
        if fm.fileExists(atPath: crashFileURL.path),
           let content = try? String(contentsOf: crashFileURL, encoding: .utf8),
           !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pendingReportText = content
            return
        }
        if fm.fileExists(atPath: sessionFileURL.path),
           let content = try? String(contentsOf: sessionFileURL, encoding: .utf8) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !trimmed.contains("clean=1") {
                var mem = "?"
                var page = "?"
                var mpv = "?"
                for part in trimmed.split(separator: ";") {
                    let kv = part.split(separator: "=", maxSplits: 1)
                    guard kv.count == 2 else { continue }
                    let k = String(kv[0])
                    let v = String(kv[1])
                    if k == "memMB" { mem = v }
                    else if k == "page" { page = v }
                    else if k == "mpv" { mpv = v }
                }
                pendingReportText = "上次可能是被系统强制关闭的（内存 \(mem) MB，页面 \(page)，mpv 实例 \(mpv)）"
            }
        }
    }

    func writeSessionSnapshot(clean: Bool) {
        let memMB = LgMemoryMetrics.currentPhysFootprintMB()
        let page = currentPageProvider?() ?? "unknown"
        let activeMpv = MpvLifecycleTracker.activeCount
        let ts = Int(Date().timeIntervalSince1970)
        let line = String(format: "clean=%d;memMB=%.1f;page=%@;mpv=%d;ts=%d\n", clean ? 1 : 0, memMB, page, activeMpv, ts)
        try? line.write(to: sessionFileURL, atomically: true, encoding: .utf8)
    }

    func copyAndDismissPendingReport() {
        if let text = pendingReportText {
            UIPasteboard.general.string = text
        }
        dismissPendingReport()
    }

    func dismissPendingReport() {
        try? FileManager.default.removeItem(at: crashFileURL)
        pendingReportText = nil
    }
}
