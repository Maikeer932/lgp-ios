import AVFoundation
import Foundation
import Libmpv
import QuartzCore
import UIKit

/// T6 + 第二批 A–D 播放器核心控制器：
/// - 问题 A：所有 `mpv_` 调用严禁在主线程执行（Debug 断言护栏），设置/命令统一走专用 `mpvCommandQueue` 异步执行，事件循环独占 `mpvQueue`。
/// - 问题 B：只要上报过 Playing，退出必报 Stopped（不依赖 mpv 返回值，使用缓存位置）；shutdown 仅发异步 quit + 置空 handle，不阻塞 dismiss。
/// - 问题 C：显式设置 `cache-secs=10`，初始化后读回全部缓存参数打日志，累计 `downloadedMB`。
/// - 问题 D：真机使用 `hwdec=videotoolbox,videotoolbox-copy`，观察 `hwdec-current` / `video-codec` / 掉帧 / 缓冲领先 / 下载速度，驱动播放诊断浮层。
@MainActor
final class MpvPlayerController: ObservableObject {
    @Published var isLoading: Bool = true
    @Published var isBuffering: Bool = false
    @Published var isPaused: Bool = false
    @Published var positionSeconds: Double = 0
    @Published var durationSeconds: Double = 0
    @Published var videoWidth: Int = 0
    @Published var videoHeight: Int = 0
    @Published var videoCodec: String = "-"
    @Published var hwdecCurrent: String = "pending"
    @Published var frameDropCount: Int = 0
    @Published var decoderFrameDropCount: Int = 0
    @Published var bufferAheadSeconds: Double = 0
    @Published var bufferEndSeconds: Double = 0
    @Published var cacheSpeedBytesPerSec: Int64 = 0
    @Published var downloadedMB: Double = 0

    @Published var audioTracks: [TrackOption] = []
    @Published var subtitleTracks: [TrackOption] = []
    @Published var playbackRestarted: Bool = false
    @Published var startupElapsedSeconds: Double = 0
    @Published var activeSubtitleId: String = "no"
    @Published var isChineseSubtitleSelected: Bool = false
    @Published var aspectMode: VideoAspectMode = .fit
    @Published var errorMessage: String? = nil
    @Published var e2eDiagDump: String = ""
    @Published var isUsingSampleBufferEngine: Bool = false
    @Published var nativeSubtitleText: String = ""

    // M1-P5 诊断浮层扩展字段（仅浮层开启时采样）
    @Published var diagEstVfFps: String = "-"
    @Published var diagContainerFps: String = "-"
    @Published var diagAvsync: String = "-"
    @Published var diagVoDelayedFrames: String = "-"
    @Published var diagVideoSync: String = "-"
    @Published var diagCurrentVo: String = "-"
    @Published var diagGpuApi: String = "-"
    @Published var diagHwdecInterop: String = "-"
    // M1-P7/P9 布局、swapchain、解码器、VP9 硬解与内存诊断字段
    @Published var diagLayoutCount: Int = 0
    @Published var diagBoundsText: String = "-"
    @Published var diagDrawableText: String = "-"
    @Published var diagScaleText: String = "-"
    @Published var diagSwapchainRebuildCount: Int = 0
    @Published var diagVideoDecoder: String = "-"
    @Published var diagVp9HwSupported: Bool = false
    @Published var diagVp9VtHwaccel: String = "-"
    @Published var diagMemoryMB: Double = 0
    @Published var networkRetryCount: Int = 0
    @Published var diagLastError: String = ""

    var isDiagOverlayVisible: Bool = false
    var isControlsOverlayVisible: Bool = true
    private var sbLastUiPosPublishTime: TimeInterval = 0
    private var sbLatestBufferedEndSec: Double = 0
    private var sbSeekHoldTargetSec: Double? = nil
    private var sbSeekHoldDeadline: TimeInterval = 0
    let activeRenderPreset: PlayerRenderPreset
    private let swapchainCounter = ThreadSafeIntCounter()
    private let vdLogLock = NSLock()
    private var vdHwdecHint: String = ""

    var probeStateString: String {
        if errorMessage != nil { return "error" }
        if playbackRestarted { return "playing" }
        if isLoading { return "loading" }
        return "idle"
    }

    private let apiClient: EmbyApiClient
    private let sessionStore: SessionStore
    let itemId: String
    let title: String
    let initialResumeTicks: Int64
    let isJoiningWatchRoom: Bool
    let e2ePlaySeq: Int

    private var ptraceCount: Int = 0
    private var didEmitMpvOpts: Bool = false
    private var isSamplingStats: Bool = false
    private var cachedInitMpvOpts: (cache: String, cacheSecs: String, maxBytes: String, readahead: String, streamBuf: String, hwdec: String)? = nil

    private var mpv: OpaquePointer?
    /// 事件循环专用队列（独占 while true mpv_wait_event）
    private let mpvQueue = DispatchQueue(label: "com.liuguang.player.mpv.events", qos: .userInitiated)
    /// 命令与属性设置专用串行队列（与事件循环分离，彻底杜绝主线程同步调用 mpv_）
    private let mpvCommandQueue = DispatchQueue(label: "com.liuguang.player.mpv.commands", qos: .userInitiated)
    private var isShuttingDown = false
    private var attachedLayer: CAMetalLayer?
    private var mpvInitialized = false
    private var pendingMpvLoadAfterInit: (url: String, startSec: Double, readahead: String, authHeader: String, shouldSetAuth: Bool)? = nil
    private weak var sampleBufferLayer: AVSampleBufferDisplayLayer?
    private var sbEngine: LgSampleBufferEngine?
    private var sbFallbackMpvParams: (url: String, startSec: Double, readahead: String, authHeader: String, shouldSetAuth: Bool)? = nil
    private var sbSubtitleCuesById: [Int: [SimpleSubtitleCue]] = [:]
    private var sbEmbeddedCues: [SimpleSubtitleCue] = []
    private var sbSelectedSubtitleId: Int? = nil
    private var sbNextSubId: Int = 1000
    private var sbLastProxyBytesTotal: Int64 = 0
    private var sbLastProxySampleTime: TimeInterval = 0
    private var sbZeroSpeedTicks: Int = 0

    private var activeMediaSourceId: String = ""
    private var activePlaySessionId: String = ""
    private var isTranscoding: Bool = false
    private var baseTranscodingUrl: String? = nil
    private var transcodeStartOffsetSec: Double = 0
    private var forceDirectForCurrentItem: Bool = false
    private var lastDirectResolvedURL: String? = nil
    private var didFallbackDirectOnce: Bool = false
    private var isUsingProxyForCurrentLoad: Bool = false
    private var lastProxyStateSnapshot: String = "none"
    private var lastProxyPortSnapshot: UInt16 = 0
    private var lastProxyProbeResult: String = "none"
    private var lastProxyProbeMs: Int = -1
    private struct PendingSeekTiming {
        let fromPct: Int
        let toPct: Int
        let seekStartUptime: TimeInterval
        var firstByteMs: Int = -1
        var newUpstream: Bool = false
        let usingProxy: Bool
    }

    private var pendingSeekTiming: PendingSeekTiming? = nil
    private var lastPrewarmState: String = "none"
    private var lastPrewarmAgeMs: Int = -1
    private var lastLoadUrlSanitized: String = "-"
    private var fallbackDirectReason: String = "none"
    private var proxyLoadID = UUID()
    private var initialProxyStart: Double = 0
    private var pendingDirectSeek: Double?
    private var firstByteReceivedForCurrentLoad: Bool = false
    private var didReportFailureForCurrentSession: Bool = false
    private var didReportFallbackForCurrentSession: Bool = false
    private var stagePresentDoneMs: Int = -1
    private var stageMpvCreatedMs: Int = -1
    private var stageLoadfileSentMs: Int = -1
    private var stageFirstByteMs: Int = -1
    private var stageFileLoadedMs: Int = -1
    private var stageFirstFrameMs: Int = -1

    private var tapBeginTime: TimeInterval = 0
    private var startupBeginTime: TimeInterval = 0
    private var firstFrameReported: Bool = false
    private var didReportPlaying: Bool = false
    private var usedResumeZeroReadahead: Bool = false
    private var usedSeekZeroReadahead: Bool = false
    private var isSeekingInFlight: Bool = false
    private var seekSettleTimeoutTask: Task<Void, Never>?
    private var seekProgressReportTask: Task<Void, Never>?
    private var alreadyRetried403: Bool = false
    private var lastUpstreamStatusCode: Int? = nil
    private var lastMpvErrorCode: Int32 = 0
    private var lastMpvErrorString: String = "unknown"
    private var recentMpvErrors: [String] = []
    private var appliedDefaultSubtitle: Bool = false

    private var lastPositionUiPublishTime: TimeInterval = 0
    private var latestRawPositionSeconds: Double = 0
    private var lastSpeedSampleTime: TimeInterval = 0
    private var accumulatedDownloadedBytes: Double = 0
    private var lastDiagUiPublishTime: TimeInterval = 0

    private let progressPolicy = ProgressReportPolicy()
    private typealias Probe = (port: UInt16, probe: LocalStreamProxy.ProxyProbeResult, probeMs: Int)
    private struct PreparedStart {
        let server: ServerProfile
        let info: PlaybackInfoResponse
        let probe: Probe?
    }
    private var startupTask: Task<PreparedStart, Error>?
    private var prefetchUsed = false
    private var metadataReadyMs = -1
    private var proxyByteMs = -1
    private var progressTimerTask: Task<Void, Never>?
    private var transcodeSeekTask: Task<Void, Never>?
    private var subtitleDownloadTask: Task<Void, Never>?
    private var proxyFirstByteWatchdogTask: Task<Void, Never>?
    private var noFirstFrameWatchdogTask: Task<Void, Never>?
    var isPictureInPictureActive: Bool = false
    var autoPipEnabled: Bool = false
    private var backgroundObserver: NSObjectProtocol?
    private var backgroundPauseCheckTask: Task<Void, Never>?

    init(
        apiClient: EmbyApiClient,
        sessionStore: SessionStore,
        itemId: String,
        title: String,
        resumeTicks: Int64 = 0,
        isJoiningWatchRoom: Bool = false,
        e2ePlaySeq: Int = 0,
        tapUptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        self.apiClient = apiClient
        self.sessionStore = sessionStore
        self.itemId = itemId
        self.title = title
        self.initialResumeTicks = resumeTicks
        self.isJoiningWatchRoom = isJoiningWatchRoom
        self.e2ePlaySeq = e2ePlaySeq
        self.activeRenderPreset = PlayerRenderPreset.effectiveForNewSession
        self.aspectMode = VideoAspectMode.fromId(sessionStore.videoAspectModeId)
        self.tapBeginTime = tapUptime

        // 仅在真正进入后台时暂停播放（不用 willResignActive，避免下拉状态栏/控制中心/通知中心时误暂停）
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleEnterBackground()
            }
        }
    }

    deinit {
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
        if let handle = mpv {
            mpv = nil
            mpvCommandQueue.async {
                Self.sendQuitCommand(to: handle)
            }
        }
    }

    private nonisolated static func assertNotMainThread(_ api: String) {
        #if DEBUG
        assert(!Thread.isMainThread, "Forbidden mpv call on main thread: \(api)")
        #endif
    }

    func attachSampleBufferLayer(_ layer: AVSampleBufferDisplayLayer) {
        sampleBufferLayer = layer
        layer.videoGravity = aspectMode.sbVideoGravity
        if isUsingSampleBufferEngine {
            layer.isHidden = false
            attachedLayer?.isHidden = true
        }
    }

    func attachLayerAndStart(_ layer: CAMetalLayer) {
        guard attachedLayer == nil, !isShuttingDown else { return }
        attachedLayer = layer
        startupBeginTime = ProcessInfo.processInfo.systemUptime
        if tapBeginTime <= 0 { tapBeginTime = startupBeginTime }
        stagePresentDoneMs = elapsedMsSinceStartup()
        PlaybackErrorReporter.shared.resetForNewPlayback()
        // 首次播放只启动一份准备任务，与 mpv 初始化并行。重试仍强制刷新。
        if let server = sessionStore.activeServer, server.hasValidSession {
            PlaybackPrewarmer.shared.invalidateAllOnPlaybackStart(exceptItemId: itemId)
            startupTask = Task(priority: .userInitiated) { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.prepareStart(server)
            }
        }
        configureAudioSession()
        updateIdleTimer()

        // 0.5.18：不再提前无条件启动 libmpv + MoltenVK（彻底消除走原生直出内核时的双引擎并发发热）；
        // 直接启动 startPlayback，仅在需要走 MPVKit 兜底时才按需懒初始化 libmpv。
        Task { [weak self] in
            await self?.startPlayback(forceFresh: false, reason: .startPlayback)
        }
    }

    private func ensureMpvInitializedAndLoad(
        url: String,
        startSec: Double,
        readahead: String,
        authHeader: String,
        shouldSetAuth: Bool
    ) {
        guard !isShuttingDown, let layer = attachedLayer else { return }
        if let handle = mpv {
            let aspectProps = aspectMode.mpvProperties
            let playSeq = e2ePlaySeq
            mpvCommandQueue.async {
                Self.assertNotMainThread("mpv_load_ready")
                Self.setStringAsyncOnQueue(handle: handle, name: "demuxer-readahead-secs", value: readahead)
                Self.setStringAsyncOnQueue(handle: handle, name: "keepaspect", value: aspectProps.keepaspect)
                Self.setStringAsyncOnQueue(handle: handle, name: "panscan", value: aspectProps.panscan)
                Self.setStringAsyncOnQueue(handle: handle, name: "video-aspect-override", value: aspectProps.aspectOverride)
                Self.setStringAsyncOnQueue(handle: handle, name: "video-unscaled", value: aspectProps.unscaled)
                if shouldSetAuth {
                    MpvHeaderPropertyHelper.setSingleHttpHeader(handle, headerLine: "X-Emby-Authorization: \(authHeader)")
                }
                let startStr = startSec > 1.0 ? "+\(Int64(startSec))" : "none"
                Self.setStringAsyncOnQueue(handle: handle, name: "start", value: startStr)
                Self.executeCommandAsyncOnQueue(handle: handle, args: ["loadfile", url, "replace"])
                E2ETraceBuffer.markPlayerStage(seq: playSeq, stage: .loadfileSent)
            }
            return
        }
        pendingMpvLoadAfterInit = (url: url, startSec: startSec, readahead: readahead, authHeader: authHeader, shouldSetAuth: shouldSetAuth)
        if !mpvInitialized {
            mpvInitialized = true
            let wid = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
            let decodeMode = sessionStore.decodeMode
            let caPath = Bundle.main.path(forResource: "cacert", ofType: "pem")
            initMpvAsyncAndRunLoop(wid: wid, decodeMode: decodeMode, caPath: caPath)
        }
    }

    func retry() {
        errorMessage = nil
        alreadyRetried403 = false
        lastUpstreamStatusCode = nil
        didFallbackDirectOnce = false
        forceDirectForCurrentItem = false
        fallbackDirectReason = "none"
        lastProxyProbeResult = "none"
        lastProxyProbeMs = -1
        lastPrewarmState = "none"
        lastPrewarmAgeMs = -1
        didReportFailureForCurrentSession = false
        didReportFallbackForCurrentSession = false
        cancelStartup()
        prefetchUsed = false
        metadataReadyMs = -1
        proxyByteMs = -1
        stageLoadfileSentMs = -1
        stageFirstByteMs = -1
        stageFileLoadedMs = -1
        stageFirstFrameMs = -1
        startupBeginTime = ProcessInfo.processInfo.systemUptime
        PlaybackErrorReporter.shared.resetForNewPlayback()
        Task {
            await startPlayback(forceFresh: true, reason: .startPlayback)
        }
    }

    func updateLayoutStats(count: Int, bounds: CGSize, drawable: CGSize, scale: CGFloat, nativeScale: CGFloat) {
        diagLayoutCount = count
        diagBoundsText = String(format: "%.1f×%.1f", bounds.width, bounds.height)
        diagDrawableText = String(format: "%.0f×%.0f", drawable.width, drawable.height)
        diagScaleText = String(format: "%.2f/%.2f", scale, nativeScale)
    }

    var livePositionSeconds: Double {
        latestRawPositionSeconds > 0 ? latestRawPositionSeconds : positionSeconds
    }

    func syncPlaybackPositionNow() {
        guard isUsingSampleBufferEngine else { return }
        positionSeconds = latestRawPositionSeconds
        bufferEndSeconds = max(latestRawPositionSeconds, sbLatestBufferedEndSec)
        bufferAheadSeconds = max(0, bufferEndSeconds - latestRawPositionSeconds)
        sbLastUiPosPublishTime = ProcessInfo.processInfo.systemUptime
    }

    func refreshDiagOverlayNow() {
        diagSwapchainRebuildCount = swapchainCounter.value
        if isUsingSampleBufferEngine {
            syncPlaybackPositionNow()
            diagMemoryMB = LgMemoryMetrics.currentPhysFootprintMB()
            return
        }
        sampleDownloadStatsAsync()
    }

    func togglePlayPause() {
        setPaused(!isPaused)
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = (!isShuttingDown && !isPaused)
    }

    func setPaused(_ paused: Bool) {
        guard !isShuttingDown else { return }
        if isUsingSampleBufferEngine, let engine = sbEngine {
            isPaused = paused
            updateIdleTimer()
            engine.setPaused(paused)
            reportProgressIfAllowed(isEvent: true)
            return
        }
        guard let handle = mpv else { return }
        isPaused = paused
        updateIdleTimer()
        setMpvFlagAsync(handle: handle, name: "pause", value: paused)
        reportProgressIfAllowed(isEvent: true)
    }

    func seek(toSeconds targetSec: Double) {
        let prevPos = max(0, latestRawPositionSeconds > 0 ? latestRawPositionSeconds : positionSeconds)
        let clamped = max(0, durationSeconds > 0 ? min(targetSec, durationSeconds) : targetSec)
        positionSeconds = clamped
        latestRawPositionSeconds = clamped
        if isTranscoding, let baseUrl = baseTranscodingUrl {
            transcodeSeekTask?.cancel()
            transcodeSeekTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self, !self.isShuttingDown else { return }
                let ticks = TimeTicks.secondsToTicks(clamped)
                self.transcodeStartOffsetSec = clamped
                let nextUrl = PlaybackStreamResolver.applyStartTimeTicks(url: baseUrl, startTimeTicks: ticks)
                self.loadUrlIntoMpv(url: nextUrl, startSec: 0)
                self.reportProgressIfAllowed(isEvent: true)
            }
        } else if isUsingSampleBufferEngine, let engine = sbEngine {
            // 锁定进度条目标 1.2s，防止松手前已在途的旧 onProgress 回写导致进度条先弹回旧位置再跳过去
            sbSeekHoldTargetSec = clamped
            sbSeekHoldDeadline = ProcessInfo.processInfo.systemUptime + 1.2
            sbLastUiPosPublishTime = ProcessInfo.processInfo.systemUptime
            engine.seek(toSeconds: clamped)
            updateNativeSubtitleForPosition(clamped)
            seekProgressReportTask?.cancel()
            seekProgressReportTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled, let self, !self.isShuttingDown else { return }
                self.reportProgressIfAllowed(isEvent: true)
            }
        } else {
            guard let handle = mpv, !isShuttingDown else { return }
            if isUsingProxyForCurrentLoad { pendingDirectSeek = clamped }
            let dur = max(durationSeconds, 1.0)
            let fromPct = min(100, max(0, Int(((prevPos / dur) * 100.0).rounded())))
            let toPct = min(100, max(0, Int(((clamped / dur) * 100.0).rounded())))
            pendingSeekTiming = PendingSeekTiming(
                fromPct: fromPct,
                toPct: toPct,
                seekStartUptime: ProcessInfo.processInfo.systemUptime,
                usingProxy: isUsingProxyForCurrentLoad
            )
            let targetStr = String(format: "%.3f", clamped)
            // 锁定 seek 在途状态，忽略 playback-restart 前 mpv 队列残留的旧 time-pos / demuxer-cache-* 事件，彻底消除缓冲条先虚涨再往回缩
            isSeekingInFlight = true
            seekSettleTimeoutTask?.cancel()
            seekSettleTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled, let self, !self.isShuttingDown else { return }
                self.isSeekingInFlight = false
                // 兜底恢复稳态预读：避免 seek 期间短暂断网导致 playback-restart 延迟时长期卡在 readahead=0
                if self.usedSeekZeroReadahead, let h = self.mpv {
                    self.usedSeekZeroReadahead = false
                    let steady = PlaybackReadaheadPolicy.steadyStateReadaheadSecs(maxCacheEnabled: self.sessionStore.isPlayerMaxCacheEnabled)
                    self.setMpvStringAsync(handle: h, name: "demuxer-readahead-secs", value: steady)
                }
            }
            // 若拖动跳出当前已缓存区间，立刻把缓冲条起点归到新位置，避免旧缓冲条残留误导
            if clamped < prevPos - 15.0 || clamped > max(bufferEndSeconds, prevPos + bufferAheadSeconds) {
                bufferAheadSeconds = 0
                bufferEndSeconds = clamped
            }
            E2ETraceBuffer.beginSeekTrace(itemId: itemId, cmd: "seek,\(targetStr),absolute+keyframes")
            // 拖拽零预读冲刺：seek 瞬间先将预读压到 0，100% 带宽/CPU 优先解码目标关键帧，
            // 待 playback-restart 出帧后再恢复稳态预读，避免拖拽时边解边拉大段预读冲垮 Wi-Fi 并拖慢出帧。
            // 旧上游连接交由 LocalStreamProxy 的 watchClientDisconnect 与新 Range 到达时的 cancelDistantOrSuspendedRelays 精准清理，
            // 不再在 mpv_command_async 尚未处理完 seek 时暴力 cancel 本地 NWConnection，避免连续拖拽误杀新连接导致 ffmpeg EOF 卡死。
            usedSeekZeroReadahead = true
            mpvCommandQueue.async {
                Self.setStringAsyncOnQueue(handle: handle, name: "demuxer-readahead-secs", value: PlaybackReadaheadPolicy.resumeInitialReadaheadSecs)
                Self.executeCommandAsyncOnQueue(handle: handle, args: ["seek", targetStr, "absolute+keyframes"])
            }
            // 连续拖拽/点按快进 1.5s 防抖合并上报，避免每秒狂打 /Sessions/Playing/Progress
            seekProgressReportTask?.cancel()
            seekProgressReportTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled, let self, !self.isShuttingDown else { return }
                self.reportProgressIfAllowed(isEvent: true)
            }
        }
    }

    func selectSubtitleTrack(id: Int?) {
        guard !isShuttingDown else { return }
        if isUsingSampleBufferEngine {
            sbSelectedSubtitleId = id
            activeSubtitleId = id.map(String.init) ?? "no"
            if id == nil {
                isChineseSubtitleSelected = false
                nativeSubtitleText = ""
                sbEngine?.selectSubtitleTrack(streamIndex: nil)
                sbEmbeddedCues.removeAll(keepingCapacity: true)
                subtitleTracks = subtitleTracks.map { t in
                    var copy = t
                    copy.isSelected = false
                    return copy
                }
            } else if let targetId = id {
                if sbSubtitleCuesById[targetId] != nil {
                    // External SRT/VTT track selected -> disable embedded demux stream
                    sbEngine?.selectSubtitleTrack(streamIndex: nil)
                    sbEmbeddedCues.removeAll(keepingCapacity: true)
                } else {
                    // Embedded subtitle track selected
                    sbEmbeddedCues.removeAll(keepingCapacity: true)
                    sbEngine?.selectSubtitleTrack(streamIndex: targetId)
                }
                subtitleTracks = subtitleTracks.map { t in
                    var copy = t
                    copy.isSelected = (t.id == targetId)
                    return copy
                }
                updateNativeSubtitleForPosition(positionSeconds)
            }
            reportProgressIfAllowed(isEvent: true)
            return
        }
        guard let handle = mpv else { return }
        let val = id.map(String.init) ?? "no"
        activeSubtitleId = val
        if id == nil {
            isChineseSubtitleSelected = false
            subtitleTracks = subtitleTracks.map { t in
                var copy = t
                copy.isSelected = false
                return copy
            }
            E2ETraceBuffer.recordPlayerDiag("[E2E] SUBOFF id=\(itemId) sid=no")
        } else if let targetId = id {
            subtitleTracks = subtitleTracks.map { t in
                var copy = t
                copy.isSelected = (t.id == targetId)
                return copy
            }
        }
        setMpvStringAsync(handle: handle, name: "sid", value: val)
        reloadTrackListAsync(handle: handle)
        reportProgressIfAllowed(isEvent: true)
    }

    /// S5：应用画面比例档位到 libmpv 并记住选择（下次播放自动沿用）。
    func applyAspectMode(_ mode: VideoAspectMode, persist: Bool = true) {
        aspectMode = mode
        if persist {
            sessionStore.videoAspectModeId = mode.rawValue
        }
        sampleBufferLayer?.videoGravity = mode.sbVideoGravity
        if isUsingSampleBufferEngine { return }
        guard let handle = mpv, !isShuttingDown else { return }
        let props = mode.mpvProperties
        let resetZoom = !isPictureInPictureActive
        mpvCommandQueue.async {
            Self.assertNotMainThread("apply_aspect_mode")
            Self.setStringAsyncOnQueue(handle: handle, name: "keepaspect", value: props.keepaspect)
            Self.setStringAsyncOnQueue(handle: handle, name: "panscan", value: props.panscan)
            Self.setStringAsyncOnQueue(handle: handle, name: "video-aspect-override", value: props.aspectOverride)
            Self.setStringAsyncOnQueue(handle: handle, name: "video-unscaled", value: props.unscaled)
            if resetZoom {
                Self.setStringAsyncOnQueue(handle: handle, name: "video-zoom", value: "0.0")
            }
        }
    }

    /// 画中画模式下的额外 `video-zoom` 补偿（退出画中画自动归零）。
    func setPipVideoZoom(_ zoom: Double) {
        let clamped = zoom.isFinite ? min(max(zoom, 0.0), 1.0) : 0.0
        guard let handle = mpv, !isShuttingDown else { return }
        let valStr = String(format: "%.4f", clamped)
        mpvCommandQueue.async {
            Self.assertNotMainThread("set_pip_video_zoom")
            Self.setStringAsyncOnQueue(handle: handle, name: "video-zoom", value: valStr)
        }
    }

    /// S5：切换到下一档画面比例并持久化，同时记录 [E2E] ASPECT 日志。
    @discardableResult
    func cycleAspectMode() -> VideoAspectMode {
        let prev = aspectMode
        let next = prev.next()
        applyAspectMode(next, persist: true)
        E2ETraceBuffer.recordPlayerDiag("[E2E] ASPECT id=\(itemId) from=\(prev.rawValue) to=\(next.rawValue) label=\(next.label)")
        return next
    }

    func selectAudioTrack(id: Int) {
        guard !isShuttingDown else { return }
        if isUsingSampleBufferEngine, let engine = sbEngine {
            engine.selectAudioTrack(streamIndex: id)
            audioTracks = audioTracks.map { t in
                var copy = t
                copy.isSelected = (t.id == id)
                return copy
            }
            reportProgressIfAllowed(isEvent: true)
            return
        }
        guard let handle = mpv else { return }
        setMpvStringAsync(handle: handle, name: "aid", value: String(id))
        reloadTrackListAsync(handle: handle)
        reportProgressIfAllowed(isEvent: true)
    }

    func setPlaybackSpeed(_ speed: Double) {
        guard !isShuttingDown else { return }
        let clamped = min(max(speed, 0.5), 3.0)
        if isUsingSampleBufferEngine, let engine = sbEngine {
            engine.setRate(clamped)
            return
        }
        guard let handle = mpv else { return }
        let speedStr = String(format: "%.2f", clamped)
        setMpvStringAsync(handle: handle, name: "speed", value: speedStr)
    }

    func seekRelative(by deltaSec: Double) {
        let base = max(positionSeconds, latestRawPositionSeconds)
        seek(toSeconds: base + deltaSec)
    }

    private func elapsedMsSinceStartup() -> Int {
        let base = tapBeginTime > 0 ? tapBeginTime : startupBeginTime
        guard base > 0 else { return -1 }
        return max(0, Int(((ProcessInfo.processInfo.systemUptime - base) * 1000.0).rounded()))
    }

    private func markFirstByteReceived() {
        guard !isShuttingDown else { return }
        if !firstByteReceivedForCurrentLoad {
            firstByteReceivedForCurrentLoad = true
            if stageFirstByteMs < 0 {
                stageFirstByteMs = elapsedMsSinceStartup()
            }
            proxyFirstByteWatchdogTask?.cancel()
            proxyFirstByteWatchdogTask = nil
        }
    }

    /// 本地中转完成首字节等待预算后，仍无数据时只回退一次。
    private func startProxyFirstByteWatchdog() {
        proxyFirstByteWatchdogTask?.cancel()
        proxyFirstByteWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: PlaybackStartupPolicy.proxyDeadlineNs)
            guard !Task.isCancelled, let self, !self.isShuttingDown else { return }
            guard self.isUsingProxyForCurrentLoad, !self.firstByteReceivedForCurrentLoad, !self.firstFrameReported else { return }
            self.fallbackToDirectPlayback(reason: "proxy_7500ms_no_first_byte")
        }
    }

    /// Q1 上报：15 秒内没有 firstFrame 自动向 `/lgroom/crash` 上报现场。
    private func startNoFirstFrameWatchdog() {
        noFirstFrameWatchdogTask?.cancel()
        noFirstFrameWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: PlaybackStartupPolicy.diagnosticDeadlineNs)
            guard !Task.isCancelled, let self, !self.isShuttingDown, !self.firstFrameReported else { return }
            let detail = "no_first_frame_15s mode=\(self.isUsingProxyForCurrentLoad ? "proxy" : "direct") err=\(self.lastMpvErrorCode):\(self.lastMpvErrorString)"
            self.reportPlaybackFailureIfNeeded(trigger: "timeout_15s", detail: detail, forceReport: false)
        }
    }

    private func buildPStageLine() -> String {
        "PSTAGE item=\(itemId) tap=0 presentDone=\(stagePresentDoneMs) mpvCreated=\(stageMpvCreatedMs) loadfileSent=\(stageLoadfileSentMs) firstByte=\(stageFirstByteMs) fileLoaded=\(stageFileLoadedMs) firstFrame=\(stageFirstFrameMs)"
    }

    /// R1：测试期真机起播首帧耗时上报（仅当开启诊断开关时发送，避免正常播放触发 429）。
    private func reportStartupTimingIfEnabled() {
        guard LgDiagnosticsSwitches.enableTestTimingReports && sessionStore.isDiagnosticsEnabled else { return }
        let deviceStr = "\(SessionStore.resolveHardwareModelIdentifier()) (iOS \(UIDevice.current.systemVersion))"
        let proxyFlag = isUsingProxyForCurrentLoad ? 1 : 0
        let fallbackFlag = didFallbackDirectOnce ? 1 : 0
        let resumeFlag = initialResumeTicks > 0 ? 1 : 0
        let msg = "item=\(itemId) tap=0 presentDone=\(stagePresentDoneMs) loadfile=\(stageLoadfileSentMs) firstByte=\(stageFirstByteMs) firstFrame=\(stageFirstFrameMs) proxy=\(proxyFlag) fallback=\(fallbackFlag) resume=\(resumeFlag) proxyProbe=\(lastProxyProbeResult) probeMs=\(lastProxyProbeMs) prewarm=\(lastPrewarmState) prewarmAgeMs=\(lastPrewarmAgeMs)"
        let snap = PlaybackErrorReporter.shared.snapshotLines()
        // RESTART 是内核恢复事件。单列真实代理回调，不把 FILE_LOADED 当成网络首字节。
        let stages = "STARTUP prefetched=\(prefetchUsed ? 1 : 0) metadataMs=\(metadataReadyMs) proxyByteMs=\(proxyByteMs) restartMs=\(stageFirstFrameMs)"
        var stackLines: [String] = [buildPStageLine(), stages, buildProxySummaryLine()]
        stackLines.append(contentsOf: snap.proxyReqs.suffix(6))
        stackLines.append(contentsOf: snap.openTraces.suffix(6))
        PlaybackErrorReporter.shared.uploadTestTimingAsync(
            exceptionClass: "IOSStartupTiming",
            activity: "player",
            appVersion: sessionStore.appVersion,
            versionCode: Int(sessionStore.appBuildCode) ?? 0,
            deviceModel: deviceStr,
            message: msg,
            stackLines: stackLines,
            galleryToken: sessionStore.getGallerySession()?.accessToken,
            appBuildCode: sessionStore.appBuildCode
        )
    }

    private func markSeekFirstByteReceived(isNewUpstream: Bool) {
        guard !isShuttingDown, var pending = pendingSeekTiming, pending.firstByteMs < 0 else { return }
        pending.firstByteMs = max(0, Int(((ProcessInfo.processInfo.systemUptime - pending.seekStartUptime) * 1000.0).rounded()))
        pending.newUpstream = isNewUpstream
        pendingSeekTiming = pending
    }

    /// S4：拖动进度条完成后上报真机 SEEK 耗时（测试期开关与 IOSStartupTiming 一致）。
    private func reportSeekTimingIfNeeded() {
        guard let pending = pendingSeekTiming else { return }
        pendingSeekTiming = nil
        let seekToFrameMs = max(0, Int(((ProcessInfo.processInfo.systemUptime - pending.seekStartUptime) * 1000.0).rounded()))
        let msg = "item=\(itemId) fromPct=\(pending.fromPct) toPct=\(pending.toPct) seekToFirstByte=\(pending.firstByteMs) seekToFrame=\(seekToFrameMs) proxy=\(pending.usingProxy ? 1 : 0) newUpstream=\(pending.newUpstream ? 1 : 0)"
        E2ETraceBuffer.recordPlayerDiag("[E2E] SEEKTIMING \(msg)")
        guard LgDiagnosticsSwitches.enableTestTimingReports && sessionStore.isDiagnosticsEnabled else { return }
        let deviceStr = "\(SessionStore.resolveHardwareModelIdentifier()) (iOS \(UIDevice.current.systemVersion))"
        let snap = PlaybackErrorReporter.shared.snapshotLines()
        var stackLines: [String] = [buildProxySummaryLine()]
        stackLines.append(contentsOf: snap.proxyReqs.suffix(6))
        PlaybackErrorReporter.shared.uploadTestTimingAsync(
            exceptionClass: "IOSSeekTiming",
            activity: "player",
            appVersion: sessionStore.appVersion,
            versionCode: Int(sessionStore.appBuildCode) ?? 0,
            deviceModel: deviceStr,
            message: msg,
            stackLines: stackLines,
            galleryToken: sessionStore.getGallerySession()?.accessToken,
            appBuildCode: sessionStore.appBuildCode
        )
    }

    private func buildProxySummaryLine() -> String {
        let liveStatus = LocalStreamProxy.shared.listenerStatus()
        let mode = isUsingProxyForCurrentLoad ? "proxy" : "direct"
        let fb = didFallbackDirectOnce ? "yes(\(fallbackDirectReason))" : "no"
        return "PROXY init=\(lastProxyStateSnapshot):\(lastProxyPortSnapshot) live=\(liveStatus.state):\(liveStatus.port) probe=\(lastProxyProbeResult)(\(lastProxyProbeMs)ms) mode=\(mode) loadUrl=\(lastLoadUrlSanitized) fallbackDirect=\(fb)"
    }

    private func reportPlaybackFailureIfNeeded(trigger: String, detail: String, forceReport: Bool) {
        if !forceReport && didReportFailureForCurrentSession { return }
        if !forceReport {
            didReportFailureForCurrentSession = true
        }
        let deviceStr = "\(SessionStore.resolveHardwareModelIdentifier()) (iOS \(UIDevice.current.systemVersion))"
        let message = "[\(trigger)] item=\(itemId) \(detail)"
        let payload = PlaybackErrorReporter.shared.buildPayload(
            appVersion: sessionStore.appVersion,
            versionCode: Int(sessionStore.appBuildCode) ?? 0,
            deviceModel: deviceStr,
            message: message,
            pstageLine: buildPStageLine(),
            proxySummaryLine: buildProxySummaryLine()
        )
        let galleryToken = sessionStore.getGallerySession()?.accessToken
        PlaybackErrorReporter.shared.uploadAsync(
            payload: payload,
            galleryToken: galleryToken,
            appBuildCode: sessionStore.appBuildCode
        )
    }

    /// P1/Q1 兜底：本地中转首字节超时、连续两次上游超时、或首帧前报错时，立刻切回直连 URL 重试，并记录上报现场。
    private func fallbackToDirectPlayback(reason: String = "proxy_timeout") {
        guard !isShuttingDown, isUsingProxyForCurrentLoad, !didFallbackDirectOnce, let handle = mpv, let rawDirect = lastDirectResolvedURL else {
            return
        }
        proxyFirstByteWatchdogTask?.cancel()
        proxyFirstByteWatchdogTask = nil
        didFallbackDirectOnce = true
        forceDirectForCurrentItem = true
        isUsingProxyForCurrentLoad = false
        fallbackDirectReason = reason
        firstByteReceivedForCurrentLoad = false
        LocalStreamProxy.shared.abortActiveUpstreams(clearSessions: true)
        let directURL = PlaybackPrewarmer.shared.redirectCache.get(key: rawDirect)?.finalURL.absoluteString ?? rawDirect
        lastLoadUrlSanitized = PlaybackErrorReporter.sanitizeURL(directURL)
        let authHeader = sessionStore.currentAuthHeader()
        let resumeSec = PlaybackStartupPolicy.directStart(
            initial: initialProxyStart, position: positionSeconds,
            started: firstFrameReported, seek: pendingDirectSeek
        )
        E2ETraceBuffer.recordPlayerDiag("[E2E] PROXY fallback=direct reason=\(reason) item=\(itemId)")
        PlaybackErrorReporter.shared.recordProxyReq("PROXY fallback=direct triggered reason=\(reason) item=\(itemId)")
        if !didReportFallbackForCurrentSession {
            didReportFallbackForCurrentSession = true
            let errHint = recentMpvErrors.joined(separator: " | ")
            let detail = errHint.isEmpty
                ? "fallback_direct_triggered reason=\(reason) mpvErr=\(lastMpvErrorCode):\(lastMpvErrorString)"
                : "fallback_direct_triggered reason=\(reason) mpvErr=\(lastMpvErrorCode):\(lastMpvErrorString) [\(errHint)]"
            reportPlaybackFailureIfNeeded(trigger: "proxy_fallback", detail: detail, forceReport: true)
        }
        mpvCommandQueue.async {
            Self.assertNotMainThread("fallbackToDirectPlayback")
            MpvHeaderPropertyHelper.setSingleHttpHeader(handle, headerLine: "X-Emby-Authorization: \(authHeader)")
            let startStr = resumeSec > 0 ? "+\(resumeSec)" : "none"
            Self.setStringAsyncOnQueue(handle: handle, name: "start", value: startStr)
            Self.executeCommandAsyncOnQueue(handle: handle, args: ["loadfile", directURL, "replace"])
        }
    }

    /// 问题 A & B：shutdown 绝不在主线程调任何同步 mpv_，只做三件事：
    /// 1. 用缓存的最后位置在后台上报 Stopped（只要上报过 Playing）；
    /// 2. 置空 handle；
    /// 3. 在 mpvCommandQueue 异步发送 quit 命令，主线程零阻塞立刻返回 dismiss。
    func shutdown() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        teardownSampleBufferEngine()
        cancelStartup()
        UIApplication.shared.isIdleTimerDisabled = false
        LocalStreamProxy.shared.abortActiveUpstreams(clearSessions: true)
        PlaybackPrewarmer.shared.cancelDetailPrewarm(itemId: itemId)
        ShortTermRangeCache.shared.pruneExpired()
        LocalStreamDiskCache.clearAllAsync()
        Self.clearMpvDiskCacheDirAsync()
        let capturedItemIdForDiag = itemId
        Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let snap = LocalStreamProxy.shared.diagnosticsSnapshot(itemId: capturedItemIdForDiag)
            let line = "[E2E] PROXYUP active=\(snap.activeCount) bytesTotal=\(snap.bytesTotal)"
            E2ETraceBuffer.recordPlayerDiag(line)
            NSLog("%@", line)
        }
        E2ETraceBuffer.record("mpv.shutdownStart(\(itemId),rep=\(didReportPlaying ? 1 : 0))")

        progressTimerTask?.cancel()
        transcodeSeekTask?.cancel()
        seekSettleTimeoutTask?.cancel()
        seekSettleTimeoutTask = nil
        seekProgressReportTask?.cancel()
        seekProgressReportTask = nil
        subtitleDownloadTask?.cancel()
        proxyFirstByteWatchdogTask?.cancel()
        proxyFirstByteWatchdogTask = nil
        noFirstFrameWatchdogTask?.cancel()
        noFirstFrameWatchdogTask = nil

        let shouldReportStop = (didReportPlaying || !activePlaySessionId.isEmpty) && !activeMediaSourceId.isEmpty
        let report = currentReportRequest(paused: true)
        let wasTranscoding = isTranscoding
        let sessionId = activePlaySessionId
        let client = apiClient

        if shouldReportStop {
            Task.detached(priority: .userInitiated) {
                try? await client.reportPlaybackStopped(report)
                if wasTranscoding && !sessionId.isEmpty {
                    await client.stopActiveEncodings(playSessionId: sessionId)
                }
            }
        } else if wasTranscoding && !sessionId.isEmpty {
            Task.detached(priority: .userInitiated) {
                await client.stopActiveEncodings(playSessionId: sessionId)
            }
        }

        E2ETraceBuffer.flushSeekTraceIfNeeded()
        if E2ETraceBuffer.isEnabled && !didEmitMpvOpts {
            didEmitMpvOpts = true
            let opts = cachedInitMpvOpts
            let line = "[E2E] MPVOPTS id=\(itemId) cache=\(opts?.cache ?? "?") cache-secs=\(opts?.cacheSecs ?? "?") demuxer-max-bytes=\(opts?.maxBytes ?? "?") demuxer-readahead-secs=\(opts?.readahead ?? "?") stream-buffer-size=\(opts?.streamBuf ?? "?") hwdec=\(opts?.hwdec ?? "?") hwdec-current=none w=? h=? codec=? pixfmt=? fps=? vdThreads=?"
            E2ETraceBuffer.recordPlayerDiag(line)
        }

        if let handle = mpv {
            mpv = nil
            let playSeq = e2ePlaySeq
            Self.sendQuitCommandDirect(to: handle)
            E2ETraceBuffer.markPlayerStage(seq: playSeq, stage: .quitSent)
        }
    }

    private nonisolated static func sendQuitCommandDirect(to handle: OpaquePointer) {
        var cArgs: [UnsafeMutablePointer<CChar>?] = [strdup("quit"), nil]
        defer {
            if let p = cArgs[0] { free(p) }
        }
        cArgs.withUnsafeMutableBufferPointer { buf in
            let constPtr = UnsafeMutableRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
            _ = mpv_command_async(handle, 0, constPtr)
        }
        mpv_wakeup(handle)
    }

    private nonisolated static func sendQuitCommand(to handle: OpaquePointer) {
        sendQuitCommandDirect(to: handle)
    }

    // MARK: - 起播流程（§6.1）

    private func cancelStartup() {
        startupTask?.cancel()
        startupTask = nil
    }

    private func matchesSession(_ server: ServerProfile) -> Bool {
        guard let current = sessionStore.activeServer else { return false }
        return current.id == server.id && current.userId == server.userId
            && current.activeUrl == server.activeUrl && current.accessToken == server.accessToken
    }

    private func prepareStart(_ server: ServerProfile) async throws -> PreparedStart {
        try Task.checkCancellation()
        let info: PlaybackInfoResponse
        if let hit = await PlaybackPrewarmer.shared.consumePrewarmedPlayback(itemId: itemId, server: server) {
            prefetchUsed = true
            info = hit
        } else {
            try Task.checkCancellation()
            guard matchesSession(server) else { throw CancellationError() }
            info = try await apiClient.getPlaybackInfo(
                userId: server.userId,
                itemId: itemId,
                reason: .startPlayback,
                startTimeTicks: initialResumeTicks
            )
        }
        try Task.checkCancellation()
        guard matchesSession(server) else { throw CancellationError() }
        metadataReadyMs = elapsedMsSinceStartup()
        var probe: Probe?
        if sessionStore.isLocalProxyEnabled, let source = info.mediaSources.first,
           source.supportsDirectPlay || source.supportsDirectStream {
            probe = await LocalStreamProxy.shared.ensureReachableListening(probeTimeoutMs: 300)
        }
        try Task.checkCancellation()
        guard matchesSession(server) else { throw CancellationError() }
        return PreparedStart(server: server, info: info, probe: probe)
    }

    private func startPlayback(forceFresh: Bool, reason: PlaybackInfoReason) async {
        guard let active = sessionStore.activeServer, active.hasValidSession else {
            isLoading = false
            errorMessage = "登录状态已失效，请重新登录"
            return
        }

        let loadID = UUID()
        proxyLoadID = loadID
        pendingDirectSeek = nil
        proxyFirstByteWatchdogTask?.cancel()
        isLoading = true
        errorMessage = nil
        firstFrameReported = false
        appliedDefaultSubtitle = false
        lastSpeedSampleTime = ProcessInfo.processInfo.systemUptime
        accumulatedDownloadedBytes = 0
        downloadedMB = 0
        progressPolicy.reset()

        do {
            let pwSnap = LocalStreamProxy.shared.prewarmStatus(for: itemId)
            lastPrewarmState = pwSnap.state
            lastPrewarmAgeMs = pwSnap.ageMs
            let info: PlaybackInfoResponse
            var earlyProbe: Probe?
            if !forceFresh, let task = startupTask {
                defer { startupTask = nil }
                let prepared = try await task.value
                guard matchesSession(prepared.server) else { throw CancellationError() }
                info = prepared.info
                earlyProbe = prepared.probe
            } else {
                PlaybackPrewarmer.shared.invalidateAllOnPlaybackStart(exceptItemId: itemId)
                info = try await apiClient.getPlaybackInfo(
                    userId: active.userId,
                    itemId: itemId,
                    reason: reason,
                    startTimeTicks: initialResumeTicks
                )
                metadataReadyMs = elapsedMsSinceStartup()
            }
            guard !isShuttingDown else { return }
            guard matchesSession(active) else { throw CancellationError() }
            E2ETraceBuffer.record(String(format: "mpv.infoDone(%@,%.2fs)", itemId, Double(metadataReadyMs) / 1000))
            guard let source = info.mediaSources.first else {
                isLoading = false
                errorMessage = "未找到可用的播放源"
                return
            }

            activeMediaSourceId = source.id
            activePlaySessionId = info.playSessionId

            let startSec = ResumeOffsetPolicy.effectiveStartSeconds(
                resumePositionTicks: initialResumeTicks,
                isJoiningWatchRoom: isJoiningWatchRoom
            )
            let startTicks = TimeTicks.secondsToTicks(startSec)

            let resolved = PlaybackStreamResolver.resolve(
                baseUrl: active.activeUrl,
                itemId: itemId,
                mediaSource: source,
                playSessionId: info.playSessionId,
                token: active.accessToken,
                startTimeTicks: startTicks
            )

            isTranscoding = resolved.isTranscoding
            baseTranscodingUrl = resolved.baseTranscodingUrl
            transcodeStartOffsetSec = resolved.isTranscoding ? startSec : 0

            let initialReadahead = PlaybackReadaheadPolicy.initialReadaheadSecs(startPositionSec: startSec)
            usedResumeZeroReadahead = (initialReadahead == PlaybackReadaheadPolicy.resumeInitialReadaheadSecs)
            recentMpvErrors.removeAll()

            let authHeader = sessionStore.currentAuthHeader()
            lastDirectResolvedURL = resolved.url
            firstByteReceivedForCurrentLoad = false
            let useLocalProxy = !resolved.isTranscoding && sessionStore.isLocalProxyEnabled && !forceDirectForCurrentItem
            var usingProxy = false
            var effectivePlayURL: String? = nil
            if useLocalProxy, let upstreamURL = URL(string: resolved.url) {
                let probeOutcome: Probe
                let listener = LocalStreamProxy.shared.listenerStatus()
                if let earlyProbe, earlyProbe.probe == .fail ||
                    (listener.state == "ready" && listener.port == earlyProbe.port) {
                    probeOutcome = earlyProbe
                } else {
                    probeOutcome = await LocalStreamProxy.shared.ensureReachableListening(probeTimeoutMs: 300)
                }
                guard !isShuttingDown else { return }
                guard matchesSession(active) else { throw CancellationError() }
                let status = LocalStreamProxy.shared.listenerStatus()
                lastProxyStateSnapshot = status.state
                lastProxyPortSnapshot = probeOutcome.port
                lastProxyProbeResult = probeOutcome.probe.rawValue
                lastProxyProbeMs = probeOutcome.probeMs
                E2ETraceBuffer.recordPlayerDiag(
                    "[E2E] PROXY item=\(itemId) seq=\(e2ePlaySeq) state=\(status.state) port=\(probeOutcome.port) probe=\(probeOutcome.probe.rawValue) probeMs=\(probeOutcome.probeMs) prewarm=\(lastPrewarmState) prewarmAgeMs=\(lastPrewarmAgeMs)"
                )
                if probeOutcome.port > 0, probeOutcome.probe != .fail {
                    let capturedApiClient = apiClient
                    let capturedUserId = active.userId
                    let capturedItemId = itemId
                    let capturedBaseUrl = active.activeUrl
                    let capturedToken = active.accessToken
                    let wantSampleBufferDiskCache = sampleBufferLayer != nil && LgSampleBufferEnginePolicy.canUseSampleBufferEngine(
                        source: source,
                        isTranscoding: resolved.isTranscoding,
                        decodeMode: sessionStore.decodeMode
                    )
                    let diskCacheMaxBytes: Int64 = {
                        guard wantSampleBufferDiskCache, sessionStore.isPlayerMaxCacheEnabled else { return 0 }
                        let mb = LgNetworkMonitor.shared.isWiFiOrWired
                            ? sessionStore.playerMaxCacheWifiMb
                            : sessionStore.playerMaxCacheMobileMb
                        return Int64(max(0, mb)) * 1024 * 1024
                    }()
                    if let proxyURL = await LocalStreamProxy.shared.registerSession(
                        itemId: itemId,
                        upstreamURL: upstreamURL,
                        headers: ["X-Emby-Authorization": authHeader],
                        isGallery: active.isGallery,
                        knownTotalLength: source.size,
                        container: source.container ?? (source.path as NSString?)?.pathExtension,
                        diskCacheMaxBytes: diskCacheMaxBytes,
                        preferredPort: probeOutcome.port,
                        refreshCallback: {
                            guard let refreshed = try? await capturedApiClient.getPlaybackInfo(
                                userId: capturedUserId,
                                itemId: capturedItemId,
                                reason: .retry403
                            ), let src = refreshed.mediaSources.first else {
                                return nil
                            }
                            let res = PlaybackStreamResolver.resolve(
                                baseUrl: capturedBaseUrl,
                                itemId: capturedItemId,
                                mediaSource: src,
                                playSessionId: refreshed.playSessionId,
                                token: capturedToken,
                                startTimeTicks: 0
                            )
                            return URL(string: res.url)
                        },
                        onFallbackDirect: { [weak self] in
                            Task { @MainActor in
                                guard self?.proxyLoadID == loadID else { return }
                                self?.fallbackToDirectPlayback(reason: "proxy_2x_3s_timeout")
                            }
                        },
                        onFirstByte: { [weak self] in
                            Task { @MainActor in
                                guard let self, !self.isShuttingDown, self.proxyLoadID == loadID, self.isUsingProxyForCurrentLoad else { return }
                                if self.proxyByteMs < 0 { self.proxyByteMs = self.elapsedMsSinceStartup() }
                                self.markFirstByteReceived()
                            }
                        },
                        onRangeFirstByte: { [weak self] _, isNewUpstream in
                            Task { @MainActor in
                                guard let self, self.proxyLoadID == loadID, self.isUsingProxyForCurrentLoad else { return }
                                self.markSeekFirstByteReceived(isNewUpstream: isNewUpstream)
                            }
                        }
                    ) {
                        usingProxy = true
                        effectivePlayURL = proxyURL.absoluteString
                    }
                }
            } else {
                lastProxyStateSnapshot = "bypass"
                lastProxyPortSnapshot = 0
                lastProxyProbeResult = "bypass"
                lastProxyProbeMs = 0
                E2ETraceBuffer.recordPlayerDiag("[E2E] PROXY state=bypass port=0 probe=bypass probeMs=0")
            }
            guard !isShuttingDown else { return }
            let finalPlayURL: String
            if let urlStr = effectivePlayURL {
                finalPlayURL = urlStr
            } else if !resolved.isTranscoding,
                      let cached = PlaybackPrewarmer.shared.redirectCache.get(key: resolved.url) {
                finalPlayURL = cached.finalURL.absoluteString
            } else {
                finalPlayURL = resolved.url
            }
            isUsingProxyForCurrentLoad = usingProxy
            lastLoadUrlSanitized = PlaybackErrorReporter.sanitizeURL(finalPlayURL)
            if usingProxy {
                initialProxyStart = startSec
                startProxyFirstByteWatchdog()
            } else {
                proxyFirstByteWatchdogTask?.cancel()
                proxyFirstByteWatchdogTask = nil
            }
            startNoFirstFrameWatchdog()

            let mpvStartSec = resolved.isTranscoding ? 0 : startSec
            let shouldSetMpvAuthHeader = !usingProxy
            let canUseSb = sampleBufferLayer != nil && LgSampleBufferEnginePolicy.canUseSampleBufferEngine(
                source: source,
                isTranscoding: resolved.isTranscoding,
                decodeMode: sessionStore.decodeMode
            )

            if canUseSb, let sbLayer = sampleBufferLayer {
                sbFallbackMpvParams = (
                    url: finalPlayURL,
                    startSec: mpvStartSec,
                    readahead: initialReadahead,
                    authHeader: authHeader,
                    shouldSetAuth: shouldSetMpvAuthHeader
                )
                startSampleBufferPlayback(
                    layer: sbLayer,
                    url: finalPlayURL,
                    startSec: mpvStartSec,
                    authHeader: shouldSetMpvAuthHeader ? authHeader : nil
                )
            } else {
                teardownSampleBufferEngine()
                if stageLoadfileSentMs < 0 {
                    stageLoadfileSentMs = elapsedMsSinceStartup()
                }
                ensureMpvInitializedAndLoad(
                    url: finalPlayURL,
                    startSec: mpvStartSec,
                    readahead: initialReadahead,
                    authHeader: authHeader,
                    shouldSetAuth: shouldSetMpvAuthHeader
                )
            }

            // 后台下载外挂字幕并 sub-add
            let extSubs = PlaybackStreamResolver.extractExternalSubtitles(
                baseUrl: active.activeUrl,
                itemId: itemId,
                mediaSource: source,
                token: active.accessToken
            )
            if !extSubs.isEmpty {
                startExternalSubtitleDownloads(extSubs)
            }
        } catch is CancellationError {
            guard !isShuttingDown else { return }
            isLoading = false
            errorMessage = "播放已取消，请重新播放"
        } catch let err as ApiError {
            guard !isShuttingDown else { return }
            isLoading = false
            if err.statusCode == 401 {
                errorMessage = "登录状态已失效，请重新登录"
            } else if err.statusCode == 403 {
                errorMessage = err.serverMessage.isEmpty ? "无权播放该影片" : err.serverMessage
            } else {
                errorMessage = err.serverMessage.isEmpty ? "网络异常，点击重试" : err.serverMessage
            }
        } catch {
            guard !isShuttingDown else { return }
            isLoading = false
            errorMessage = "网络异常，点击重试"
        }
    }

    private func loadUrlIntoMpv(url: String, startSec: Double) {
        guard let handle = mpv, !isShuttingDown else { return }
        let startStr = startSec > 0 ? String(format: "%.3f", startSec) : "none"
        mpvCommandQueue.async {
            Self.setStringAsyncOnQueue(handle: handle, name: "start", value: startStr)
            Self.executeCommandAsyncOnQueue(handle: handle, args: ["loadfile", url, "replace"])
        }
    }

    private func startExternalSubtitleDownloads(_ specs: [ExternalSubtitleSpec]) {
        subtitleDownloadTask?.cancel()
        subtitleDownloadTask = Task { [weak self] in
            guard let self else { return }
            for (idx, spec) in specs.enumerated() {
                guard !Task.isCancelled, !self.isShuttingDown else { return }
                let fileName = "\(self.itemId)_sub_\(idx).srt"
                if let localURL = await self.apiClient.downloadExternalSubtitle(urlString: spec.url, localFileName: fileName) {
                    guard !Task.isCancelled, !self.isShuttingDown else { return }
                    if self.isUsingSampleBufferEngine {
                        if let raw = SimpleSubtitleParser.decodeText(from: localURL) {
                            let cues = SimpleSubtitleParser.parse(content: raw)
                            if !cues.isEmpty {
                                self.registerNativeExternalSubtitle(spec: spec, cues: cues)
                                self.diagLastError = "sub:ext(\(cues.count)句) sel=\(self.sbSelectedSubtitleId.map(String.init) ?? "nil")"
                            } else {
                                self.diagLastError = "sub:extParse0 len=\(raw.count)"
                            }
                        } else {
                            self.diagLastError = "sub:extDecodeFail"
                        }
                    } else if let handle = self.mpv {
                        self.executeMpvCommandAsync(handle: handle, args: ["sub-add", localURL.path, "auto", spec.title, spec.language ?? ""])
                        self.reloadTrackListAsync(handle: handle)
                    }
                }
            }
        }
    }

    // MARK: - Apple 原生底层 AVSampleBufferDisplayLayer 直出内核（FFmpeg 拆包 + VideoToolbox 零拷贝直出）

    private func startSampleBufferPlayback(
        layer: AVSampleBufferDisplayLayer,
        url: String,
        startSec: Double,
        authHeader: String?
    ) {
        teardownSampleBufferEngine()
        isUsingSampleBufferEngine = true
        nativeSubtitleText = ""
        sbSubtitleCuesById.removeAll()
        sbEmbeddedCues.removeAll()
        sbSelectedSubtitleId = nil
        sbNextSubId = 1000
        subtitleTracks = []
        audioTracks = []
        sbLastProxyBytesTotal = LocalStreamProxy.shared.diagnosticsSnapshot(itemId: itemId).bytesTotal
        sbLastProxySampleTime = ProcessInfo.processInfo.systemUptime
        sbZeroSpeedTicks = 0

        // 原生直出内核内存队列保持 64 MiB / 25s（稳妥覆盖 4K60 双击快进 10s 热队列瞬切，同时不发热）；
        // 150M / 1G 大缓存由 LocalStreamDiskCache 落盘承担
        let maxCacheBytes = 64 * 1024 * 1024
        let maxAheadSec: Double = 25.0

        layer.videoGravity = aspectMode.sbVideoGravity
        layer.isHidden = false
        attachedLayer?.isHidden = true

        hwdecCurrent = "VideoToolbox (零拷贝直出)"
        diagCurrentVo = "AVSampleBufferDisplayLayer"
        diagGpuApi = "native"
        diagVideoSync = "AVSampleBufferRenderSynchronizer"
        diagLastError = ""

        if stageLoadfileSentMs < 0 {
            stageLoadfileSentMs = elapsedMsSinceStartup()
        }

        let callbacks = LgSampleBufferEngine.Callbacks(
            onMetadataReady: { [weak self] meta in
                Task { @MainActor [weak self] in
                    guard let self, self.isUsingSampleBufferEngine, !self.isShuttingDown else { return }
                    if meta.durationSec > 0 { self.durationSeconds = meta.durationSec }
                    if meta.videoWidth > 0 { self.videoWidth = meta.videoWidth }
                    if meta.videoHeight > 0 { self.videoHeight = meta.videoHeight }
                    self.videoCodec = meta.videoCodec
                    self.diagContainerFps = String(format: "%.2f", meta.fps)
                    self.diagEstVfFps = String(format: "%.2f", meta.fps)
                    self.audioTracks = meta.audioTracks
                    if !meta.subtitleTracks.isEmpty {
                        // Merge embedded subtitle tracks with any already-downloaded external tracks
                        let existingExt = self.subtitleTracks.filter { $0.isExternal }
                        var merged = meta.subtitleTracks + existingExt
                        if self.sbSelectedSubtitleId == nil {
                            let pref = self.sessionStore.subtitlePreference
                            let chosenId: Int? = {
                                switch pref {
                                case .off:
                                    return nil
                                case .chinese:
                                    return merged.first(where: { Self.isChineseTrack($0) })?.id ?? merged.first?.id
                                case .original:
                                    return merged.first?.id
                                }
                            }()
                            self.sbSelectedSubtitleId = chosenId
                            self.activeSubtitleId = chosenId.map(String.init) ?? "no"
                            if let cid = chosenId, self.sbSubtitleCuesById[cid] == nil {
                                self.sbEngine?.selectSubtitleTrack(streamIndex: cid)
                            } else {
                                self.sbEngine?.selectSubtitleTrack(streamIndex: nil)
                            }
                        }
                        merged = merged.map { t in
                            var copy = t
                            copy.isSelected = (t.id == self.sbSelectedSubtitleId)
                            return copy
                        }
                        self.subtitleTracks = merged
                    }
                }
            },
            onFirstFrame: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.isUsingSampleBufferEngine, !self.isShuttingDown else { return }
                    self.noFirstFrameWatchdogTask?.cancel()
                    self.noFirstFrameWatchdogTask = nil
                    if !self.firstFrameReported {
                        self.firstFrameReported = true
                        self.stageFirstFrameMs = self.elapsedMsSinceStartup()
                        self.startupElapsedSeconds = Double(self.stageFirstFrameMs) / 1000.0
                    }
                    self.isLoading = false
                    self.isBuffering = false
                    self.playbackRestarted = true
                    self.errorMessage = nil
                    if !self.didReportPlaying {
                        self.didReportPlaying = true
                        self.reportProgressIfAllowed(isEvent: true)
                    }
                }
            },
            onProgress: { [weak self] pos, bufEnd in
                Task { @MainActor [weak self] in
                    guard let self, self.isUsingSampleBufferEngine, !self.isShuttingDown else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    // 若刚刚执行过 seek，在 1.2s 窗口内丢弃明显属于旧位置的在途回调，彻底杜绝松手回弹
                    if let holdTarget = self.sbSeekHoldTargetSec {
                        if abs(pos - holdTarget) <= 6.0 || now >= self.sbSeekHoldDeadline {
                            self.sbSeekHoldTargetSec = nil
                        } else {
                            return
                        }
                    }
                    self.latestRawPositionSeconds = pos
                    var effectiveBufEnd = bufEnd
                    if self.durationSeconds > 1.0 {
                        let frac = pos / self.durationSeconds
                        LocalStreamProxy.shared.updateDiskCachePlaybackProgress(
                            itemId: self.itemId,
                            fraction: frac,
                            durationSec: self.durationSeconds
                        )
                        if let diskFrac = LocalStreamProxy.shared.diskCacheBufferFraction(
                            itemId: self.itemId,
                            approxFraction: frac
                        ) {
                            effectiveBufEnd = max(effectiveBufEnd, diskFrac * self.durationSeconds)
                        }
                    }
                    self.sbLatestBufferedEndSec = effectiveBufEnd
                    // 字幕保持 0.25s 精度查表（仅文案真正变更时才改 @Published nativeSubtitleText）
                    self.updateNativeSubtitleForPosition(pos)

                    // 降低全屏无控制栏时的 SwiftUI 重绘频率：控制栏隐藏且无诊断浮层时每 2s 同步一次进度，
                    // 控制栏或诊断浮层展开时保持 0.5s 丝滑刷新，彻底消除 4Hz 全屏视图树重建发热
                    let uiInterval: TimeInterval = (self.isControlsOverlayVisible || self.isDiagOverlayVisible) ? 0.5 : 2.0
                    if now - self.sbLastUiPosPublishTime >= uiInterval {
                        self.sbLastUiPosPublishTime = now
                        self.positionSeconds = pos
                        self.bufferEndSeconds = effectiveBufEnd
                        self.bufferAheadSeconds = max(0, effectiveBufEnd - pos)
                    }

                    // 从 LocalStreamProxy 以 1.0s 窗口 + EMA 平滑采样下载网速（配合 256KB 上报粒度，起播立刻有数且不跳动）
                    let dt = now - self.sbLastProxySampleTime
                    if dt >= 1.0 {
                        let snap = LocalStreamProxy.shared.diagnosticsSnapshot(itemId: self.itemId)
                        let deltaBytes = max(0, snap.bytesTotal - self.sbLastProxyBytesTotal)
                        let instantBps = Double(deltaBytes) / dt
                        let nextSpeed: Int64
                        if deltaBytes == 0 {
                            self.sbZeroSpeedTicks += 1
                            if self.sbZeroSpeedTicks >= 3 {
                                nextSpeed = 0
                            } else {
                                nextSpeed = Int64(Double(self.cacheSpeedBytesPerSec) * 0.6)
                            }
                        } else {
                            self.sbZeroSpeedTicks = 0
                            let prev = Double(self.cacheSpeedBytesPerSec)
                            let smoothed = prev > 0 ? (prev * 0.60 + instantBps * 0.40) : instantBps
                            nextSpeed = Int64(smoothed)
                        }
                        if abs(nextSpeed - self.cacheSpeedBytesPerSec) >= 32_768 || (nextSpeed == 0 && self.cacheSpeedBytesPerSec != 0) {
                            self.cacheSpeedBytesPerSec = nextSpeed
                        }
                        self.sbLastProxyBytesTotal = snap.bytesTotal
                        self.sbLastProxySampleTime = now
                        if self.isDiagOverlayVisible {
                            self.downloadedMB = Double(snap.bytesTotal) / (1024.0 * 1024.0)
                            self.diagMemoryMB = LgMemoryMetrics.currentPhysFootprintMB()
                        }
                    }
                    self.reportProgressIfAllowed(isEvent: false)
                }
            },
            onEmbeddedSubtitleCue: { [weak self] cue in
                Task { @MainActor [weak self] in
                    guard let self, self.isUsingSampleBufferEngine, !self.isShuttingDown else { return }
                    self.sbEmbeddedCues.append(cue)
                    // 仅清理已播完 5 秒的过期字幕，绝不误删当前或未来已缓冲的字幕
                    let cutoff = self.positionSeconds - 5.0
                    if self.sbEmbeddedCues.count > 120 {
                        self.sbEmbeddedCues.removeAll { $0.endSec < cutoff }
                    }
                    self.updateNativeSubtitleForPosition(self.positionSeconds)
                }
            },
            onSeekReset: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.isUsingSampleBufferEngine else { return }
                    self.sbEmbeddedCues.removeAll(keepingCapacity: true)
                    self.nativeSubtitleText = ""
                }
            },
            onBufferingChanged: { [weak self] buffering in
                Task { @MainActor [weak self] in
                    guard let self, self.isUsingSampleBufferEngine, !self.isShuttingDown else { return }
                    self.isBuffering = buffering
                }
            },
            onAutoPaused: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.isUsingSampleBufferEngine, !self.isShuttingDown else { return }
                    self.isPaused = true
                    self.updateIdleTimer()
                    self.reportProgressIfAllowed(isEvent: true)
                }
            },
            onEnded: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.isUsingSampleBufferEngine, !self.isShuttingDown else { return }
                    self.isPaused = true
                    self.updateIdleTimer()
                    self.reportProgressIfAllowed(isEvent: true)
                }
            },
            onFailure: { [weak self] reason in
                Task { @MainActor [weak self] in
                    guard let self, self.isUsingSampleBufferEngine, !self.isShuttingDown else { return }
                    NSLog("[Player] LgSampleBufferEngine failed (%@), falling back to MPVKit", reason)
                    self.diagLastError = "直出回退MPV: \(reason)"
                    self.fallbackFromSampleBufferToMpv()
                }
            }
        )

        let engine = LgSampleBufferEngine(
            displayLayer: layer,
            maxBufferBytes: maxCacheBytes,
            maxBufferAheadSec: maxAheadSec,
            callbacks: callbacks
        )
        sbEngine = engine
        engine.start(url: url, startSec: startSec, authHeader: authHeader)
    }

    private static func isChineseTrack(_ track: TrackOption) -> Bool {
        let lang = (track.language ?? "").lowercased()
        let title = track.title.lowercased()
        return lang.contains("zh") || lang.contains("chi") || lang.contains("chs") || lang.contains("cht")
            || title.contains("中") || title.contains("简体") || title.contains("繁体")
    }

    private func registerNativeExternalSubtitle(spec: ExternalSubtitleSpec, cues: [SimpleSubtitleCue]) {
        let id = sbNextSubId
        sbNextSubId += 1
        sbSubtitleCuesById[id] = cues

        let tempTrack = TrackOption(
            id: id,
            title: spec.title,
            language: spec.language,
            isExternal: true,
            isSelected: false,
            codec: "srt"
        )
        let isZh = Self.isChineseTrack(tempTrack)
        let pref = sessionStore.subtitlePreference
        let currentSelectedTrack = subtitleTracks.first(where: { $0.id == sbSelectedSubtitleId })
        let currentIsZh = currentSelectedTrack.map { Self.isChineseTrack($0) } ?? false

        let shouldSelect: Bool = {
            switch pref {
            case .off:
                return false
            case .chinese:
                // 若当前未选字幕，或当前选的是非中文而新到的外挂是中文，立刻切到外挂中字
                return sbSelectedSubtitleId == nil || (isZh && !currentIsZh)
            case .original:
                return sbSelectedSubtitleId == nil
            }
        }()

        if shouldSelect {
            sbSelectedSubtitleId = id
            activeSubtitleId = String(id)
            isChineseSubtitleSelected = isZh
            sbEngine?.selectSubtitleTrack(streamIndex: nil)
            sbEmbeddedCues.removeAll(keepingCapacity: true)
            subtitleTracks = subtitleTracks.map { t in
                var copy = t
                copy.isSelected = false
                return copy
            }
        }
        let option = TrackOption(
            id: id,
            title: spec.title,
            language: spec.language,
            isExternal: true,
            isSelected: shouldSelect,
            codec: "srt"
        )
        subtitleTracks.append(option)
        if shouldSelect {
            updateNativeSubtitleForPosition(positionSeconds)
        }
    }

    private func updateNativeSubtitleForPosition(_ seconds: Double) {
        guard isUsingSampleBufferEngine, let sid = sbSelectedSubtitleId else {
            if !nativeSubtitleText.isEmpty { nativeSubtitleText = "" }
            return
        }
        let text: String
        if let extCues = sbSubtitleCuesById[sid] {
            text = SimpleSubtitleParser.activeText(in: extCues, at: seconds)
        } else {
            let active = sbEmbeddedCues.filter { seconds >= $0.startSec && seconds <= $0.endSec }
            text = active.map(\.text).joined(separator: "\n")
        }
        if text != nativeSubtitleText {
            nativeSubtitleText = text
        }
    }

    private func fallbackFromSampleBufferToMpv() {
        let params = sbFallbackMpvParams
        sbFallbackMpvParams = nil
        teardownSampleBufferEngine()
        guard let params, !isShuttingDown else { return }
        ensureMpvInitializedAndLoad(
            url: params.url,
            startSec: params.startSec,
            readahead: params.readahead,
            authHeader: params.authHeader,
            shouldSetAuth: params.shouldSetAuth
        )
    }

    private func teardownSampleBufferEngine() {
        sbEngine?.stop()
        sbEngine = nil
        sampleBufferLayer?.isHidden = true
        attachedLayer?.isHidden = false
        isUsingSampleBufferEngine = false
        nativeSubtitleText = ""
        sbSubtitleCuesById.removeAll()
        sbEmbeddedCues.removeAll()
        sbSelectedSubtitleId = nil
    }

    // MARK: - libmpv 后台初始化与事件循环（§6.3 & 问题 A/C/D）

    private nonisolated static func mpvDiskCacheDirectoryURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("lg_mpv_disk_cache", isDirectory: true)
    }

    private nonisolated static func prepareFreshMpvDiskCacheDir() -> String? {
        guard let dir = mpvDiskCacheDirectoryURL() else { return nil }
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    private nonisolated static func clearMpvDiskCacheDirAsync() {
        guard let dir = mpvDiskCacheDirectoryURL() else { return }
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func initMpvAsyncAndRunLoop(wid: Int64, decodeMode: DecodeModeOption, caPath: String?) {
        let playSeq = e2ePlaySeq
        let renderPreset = activeRenderPreset
        let maxCacheEnabled = sessionStore.isPlayerMaxCacheEnabled
        let activeMaxCacheMb = LgNetworkMonitor.shared.isWiFiOrWired
            ? sessionStore.playerMaxCacheWifiMb
            : sessionStore.playerMaxCacheMobileMb
        let bundledFontsDir: String? = {
            if let path = Bundle.main.resourceURL?.appendingPathComponent("Fonts", isDirectory: true).path,
               FileManager.default.fileExists(atPath: path) {
                return path
            }
            return nil
        }()
        mpvQueue.async { [weak self] in
            Self.assertNotMainThread("mpv_create/initialize")
            guard let self else { return }
            guard let handle = mpv_create() else {
                Task { @MainActor [weak self] in
                    self?.cancelStartup()
                    self?.isLoading = false
                    self?.errorMessage = "播放器内核初始化失败"
                }
                return
            }
            MpvLifecycleTracker.increment()

            // 先设 profile=fast，再设缓存与渲染选项，避免被 profile 覆盖
            mpv_set_option_string(handle, "profile", "fast")
            mpv_set_option_string(handle, "scale", "bilinear")
            mpv_set_option_string(handle, "dscale", "bilinear")
            mpv_set_option_string(handle, "cscale", "bilinear")
            mpv_set_option_string(handle, "deband", "no")
            mpv_set_option_string(handle, "interpolation", "no")
            mpv_set_option_string(handle, "video-sync", "audio")
            mpv_set_option_string(handle, "framedrop", "vo")
            mpv_set_option_string(handle, "vd-lavc-dr", "yes")

            // 缓存参数：普通模式 48MiB/24MiB + 30s 预读，最大缓存模式 90s 预读，
            // 保持丝滑解码同时避免数百 MB 瞬时突刺冲垮手机 Wi-Fi 队列
            mpv_set_option_string(handle, "cache", "yes")
            if maxCacheEnabled && activeMaxCacheMb > 0, let cacheDir = Self.prepareFreshMpvDiskCacheDir() {
                let backMb = min(max(activeMaxCacheMb / 4, 32), 512)
                mpv_set_option_string(handle, "cache-on-disk", "yes")
                mpv_set_option_string(handle, "demuxer-cache-dir", cacheDir)
                mpv_set_option_string(handle, "demuxer-max-bytes", "\(activeMaxCacheMb)MiB")
                mpv_set_option_string(handle, "demuxer-max-back-bytes", "\(backMb)MiB")
                mpv_set_option_string(handle, "demuxer-readahead-secs", PlaybackReadaheadPolicy.maxCacheReadaheadSecs)
            } else {
                mpv_set_option_string(handle, "cache-on-disk", "no")
                mpv_set_option_string(handle, "demuxer-max-bytes", "48MiB")
                mpv_set_option_string(handle, "demuxer-max-back-bytes", "24MiB")
                mpv_set_option_string(handle, "demuxer-readahead-secs", PlaybackReadaheadPolicy.normalReadaheadSecs)
            }
            mpv_set_option_string(handle, "cache-pause-initial", "no")
            mpv_set_option_string(handle, "cache-pause-wait", "0.35")
            mpv_set_option_string(handle, "demuxer-seekable-cache", "yes")
            mpv_set_option_string(handle, "hr-seek", "no")
            mpv_set_option_string(handle, "demuxer-lavf-probesize", "524288")
            mpv_set_option_string(handle, "demuxer-lavf-analyzeduration", "0.5")
            mpv_set_option_string(handle, "demuxer-lavf-o", "reconnect=1,reconnect_streamed=1,reconnect_delay_max=2,http_persistent=1,multiple_requests=1")

            mpv_set_option_string(handle, "network-timeout", "20")
            mpv_set_option_string(handle, "tls-verify", "yes")
            if let caPath {
                mpv_set_option_string(handle, "tls-ca-file", caPath)
            }
            mpv_set_option_string(handle, "audio-pitch-correction", "yes")

            mpv_set_option_string(handle, "sub-auto", "no")
            if let fontsDir = bundledFontsDir {
                mpv_set_option_string(handle, "sub-fonts-dir", fontsDir)
                mpv_set_option_string(handle, "sub-font", "Noto Sans SC")
            } else {
                mpv_set_option_string(handle, "sub-font", "PingFang SC")
            }
            mpv_set_option_string(handle, "sub-scale-with-window", "yes")
            mpv_set_option_string(handle, "sub-back-color", "#00000000")
            mpv_set_option_string(handle, "keep-open", "yes")
            mpv_set_option_string(handle, "save-position-on-quit", "no")

            // 问题 D：真机优先 videotoolbox，若 MoltenVK/Vulkan 无法 zero-copy 自动回退 videotoolbox-copy 硬解（不退软解）
            var widVal = wid
            mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &widVal)
            mpv_set_option_string(handle, "vo", "gpu-next")
            mpv_set_option_string(handle, "gpu-api", "vulkan")
            mpv_set_option_string(handle, "gpu-context", "moltenvk")
            LgVideoToolboxProbe.prepareOnce()
            #if targetEnvironment(simulator)
            let hwdec = "no"
            #else
            let hwdec: String = {
                if decodeMode == .software { return "no" }
                if renderPreset == .preset5 { return "videotoolbox-copy" }
                if renderPreset == .preset8 || renderPreset == .preset11 { return "videotoolbox" }
                return "videotoolbox,videotoolbox-copy"
            }()
            #endif
            mpv_set_option_string(handle, "hwdec", hwdec)
            mpv_set_option_string(handle, "hwdec-codecs", "all")

            // M1-P5/P7/P9：真机渲染预设覆盖项（默认与 E2E 均为预设 8）
            switch renderPreset {
            case .preset1:
                break
            case .preset2:
                mpv_set_option_string(handle, "display-fps-override", "60")
            case .preset3:
                mpv_set_option_string(handle, "display-fps-override", "120")
            case .preset4:
                mpv_set_option_string(handle, "vulkan-swap-mode", "mailbox")
            case .preset5:
                break // 已在上方 hwdec 分支生效
            case .preset6:
                mpv_set_option_string(handle, "video-sync", "display-resample")
            case .preset7, .preset8:
                break // 预设 7/8 在 MpvMetalLayerView 生效
            case .preset10:
                mpv_set_option_string(handle, "vd-lavc-dr", "no")
            case .preset11:
                break // 已在上方 hwdec=videotoolbox + VTRegisterSupplementalVideoDecoderIfAvailable 生效
            }

            // M1-P7/P9/P13：全局保持 warn，仅将 vo/vd（E2E 时加 ffmpeg/demux/stream）提到 v
            let msgLevel = E2ETraceBuffer.isEnabled
                ? "all=warn,vo=v,vd=v,ffmpeg=v,demux=v,stream=v"
                : "all=warn,vo=v,vd=v"
            mpv_set_option_string(handle, "msg-level", msgLevel)
            mpv_request_log_messages(handle, "v")

            let initStatus = mpv_initialize(handle)
            if initStatus < 0 {
                mpv_terminate_destroy(handle)
                MpvLifecycleTracker.decrement()
                Task { @MainActor [weak self] in
                    self?.cancelStartup()
                    self?.isLoading = false
                    self?.errorMessage = "播放器内核启动失败 (\(initStatus))"
                }
                return
            }
            E2ETraceBuffer.markPlayerStage(seq: playSeq, stage: .mpvCreated)
            Task { @MainActor [weak self] in
                guard let self, self.stageMpvCreatedMs < 0 else { return }
                self.stageMpvCreatedMs = self.elapsedMsSinceStartup()
            }

            // 生产环境在播放恢复后读取诊断参数，起播前仅为 E2E 留存初始化值。
            if E2ETraceBuffer.isEnabled {
                // 问题 C：读回真正生效的缓存参数并打进日志
                let effMaxBytes = Self.getStringOnQueue(handle: handle, name: "demuxer-max-bytes") ?? "?"
                let effReadahead = Self.getStringOnQueue(handle: handle, name: "demuxer-readahead-secs") ?? "?"
                let effCache = Self.getStringOnQueue(handle: handle, name: "cache") ?? "?"
                let effCacheSecs = Self.getStringOnQueue(handle: handle, name: "cache-secs") ?? "?"
                let effBackBytes = Self.getStringOnQueue(handle: handle, name: "demuxer-max-back-bytes") ?? "?"
                let effStreamBuf = Self.getStringOnQueue(handle: handle, name: "stream-buffer-size") ?? "?"
                let effHwdecInit = Self.getStringOnQueue(handle: handle, name: "hwdec") ?? "?"
                Task { @MainActor [weak self] in
                    self?.cachedInitMpvOpts = (
                        cache: effCache,
                        cacheSecs: effCacheSecs,
                        maxBytes: effMaxBytes,
                        readahead: effReadahead,
                        streamBuf: effStreamBuf,
                        hwdec: effHwdecInit
                    )
                }
                NSLog(
                    "[Player] mpv_opts demuxer-max-bytes=%@ demuxer-readahead-secs=%@ cache=%@ cache-secs=%@ demuxer-max-back-bytes=%@ stream-buffer-size=%@",
                    effMaxBytes, effReadahead, effCache, effCacheSecs, effBackBytes, effStreamBuf
                )
            }

            // 全部用 observe_property 异步事件推送，杜绝主线程主动同步 get_property
            mpv_observe_property(handle, 1, "time-pos", MPV_FORMAT_DOUBLE)
            mpv_observe_property(handle, 2, "duration", MPV_FORMAT_DOUBLE)
            mpv_observe_property(handle, 3, "pause", MPV_FORMAT_FLAG)
            mpv_observe_property(handle, 4, "paused-for-cache", MPV_FORMAT_FLAG)
            mpv_observe_property(handle, 5, "track-list/count", MPV_FORMAT_INT64)
            mpv_observe_property(handle, 6, "video-params/w", MPV_FORMAT_INT64)
            mpv_observe_property(handle, 7, "video-params/h", MPV_FORMAT_INT64)
            mpv_observe_property(handle, 8, "hwdec-current", MPV_FORMAT_STRING)
            mpv_observe_property(handle, 9, "frame-drop-count", MPV_FORMAT_INT64)
            mpv_observe_property(handle, 10, "decoder-frame-drop-count", MPV_FORMAT_INT64)
            mpv_observe_property(handle, 11, "video-codec", MPV_FORMAT_STRING)
            mpv_observe_property(handle, 12, "demuxer-cache-duration", MPV_FORMAT_DOUBLE)
            mpv_observe_property(handle, 13, "cache-speed", MPV_FORMAT_INT64)
            mpv_observe_property(handle, 14, "sid", MPV_FORMAT_STRING)
            mpv_observe_property(handle, 15, "demuxer-cache-time", MPV_FORMAT_DOUBLE)

            Task { @MainActor [weak self] in
                guard let self else {
                    DispatchQueue.global(qos: .userInitiated).async { Self.sendQuitCommand(to: handle) }
                    return
                }
                if self.isShuttingDown {
                    self.mpvCommandQueue.async { Self.sendQuitCommand(to: handle) }
                    return
                }
                self.mpv = handle
                if let pending = self.pendingMpvLoadAfterInit {
                    self.pendingMpvLoadAfterInit = nil
                    self.ensureMpvInitializedAndLoad(
                        url: pending.url,
                        startSec: pending.startSec,
                        readahead: pending.readahead,
                        authHeader: pending.authHeader,
                        shouldSetAuth: pending.shouldSetAuth
                    )
                }
            }

            // 事件循环（独占 mpvQueue）
            var lastTimePosDispatch: TimeInterval = 0
            var lastCacheDurationDispatch: TimeInterval = 0
            var lastCacheTimeDispatch: TimeInterval = 0
            var lastCacheSpeedDispatch: TimeInterval = 0
            while true {
                guard let eventPtr = mpv_wait_event(handle, 0.25) else { continue }
                let event = eventPtr.pointee
                if event.event_id == MPV_EVENT_SHUTDOWN {
                    break
                }
                if event.event_id == MPV_EVENT_NONE {
                    continue
                }
                switch event.event_id {
                case MPV_EVENT_PROPERTY_CHANGE:
                    if let propPtr = event.data?.assumingMemoryBound(to: mpv_event_property.self) {
                        let prop = propPtr.pointee
                        let name = prop.name.map { String(cString: $0) } ?? ""
                        let fmt = prop.format
                        var doubleVal: Double? = nil
                        var flagVal: Bool? = nil
                        var intVal: Int64? = nil
                        var stringVal: String? = nil
                        if fmt == MPV_FORMAT_DOUBLE, let d = prop.data?.assumingMemoryBound(to: Double.self) {
                            doubleVal = d.pointee
                        } else if fmt == MPV_FORMAT_FLAG, let f = prop.data?.assumingMemoryBound(to: Int32.self) {
                            flagVal = (f.pointee != 0)
                        } else if fmt == MPV_FORMAT_INT64, let i = prop.data?.assumingMemoryBound(to: Int64.self) {
                            intVal = i.pointee
                        } else if fmt == MPV_FORMAT_STRING, let sPtr = prop.data?.assumingMemoryBound(to: UnsafePointer<CChar>?.self).pointee {
                            stringVal = String(cString: sPtr)
                        }
                        if E2ETraceBuffer.isEnabled {
                            if name == "time-pos", let v = doubleVal, v.isFinite {
                                E2ETraceBuffer.markSeekTimePos(v)
                            } else if name == "cache-speed", let i = intVal {
                                E2ETraceBuffer.markSeekNetActivity(speedBytes: i, cacheDur: nil)
                            } else if name == "demuxer-cache-duration", let v = doubleVal, v.isFinite {
                                E2ETraceBuffer.markSeekNetActivity(speedBytes: nil, cacheDur: v)
                            }
                        }
                        let now = ProcessInfo.processInfo.systemUptime
                        if name == "time-pos" {
                            if (now - lastTimePosDispatch) < 0.45 { continue }
                            lastTimePosDispatch = now
                        } else if name == "demuxer-cache-duration" {
                            if (now - lastCacheDurationDispatch) < 0.50 { continue }
                            lastCacheDurationDispatch = now
                        } else if name == "demuxer-cache-time" {
                            if (now - lastCacheTimeDispatch) < 0.45 { continue }
                            lastCacheTimeDispatch = now
                        } else if name == "cache-speed" {
                            if (now - lastCacheSpeedDispatch) < 0.50 { continue }
                            lastCacheSpeedDispatch = now
                        }
                        Task { @MainActor [weak self] in
                            self?.handlePropertyChange(
                                name: name,
                                doubleVal: doubleVal,
                                flagVal: flagVal,
                                intVal: intVal,
                                stringVal: stringVal
                            )
                        }
                    }

                case MPV_EVENT_SEEK:
                    if E2ETraceBuffer.isEnabled {
                        let hr = Self.getStringOnQueue(handle: handle, name: "hr-seek") ?? "?"
                        E2ETraceBuffer.markSeekEvent(hrSeek: hr)
                    }

                case MPV_EVENT_PLAYBACK_RESTART:
                    E2ETraceBuffer.markSeekRestart()
                    Task { @MainActor [weak self] in
                        self?.handlePlaybackRestart()
                    }

                case MPV_EVENT_LOG_MESSAGE:
                    if let msgPtr = event.data?.assumingMemoryBound(to: mpv_event_log_message.self) {
                        let prefix = msgPtr.pointee.prefix.map { String(cString: $0) } ?? ""
                        let text = msgPtr.pointee.text.map { String(cString: $0) } ?? ""
                        let lvl = msgPtr.pointee.log_level
                        if E2ETraceBuffer.isEnabled {
                            E2ETraceBuffer.recordOpenTrace(seq: playSeq, prefix: prefix, text: text)
                        }
                        if lvl.rawValue <= MPV_LOG_LEVEL_WARN.rawValue {
                            let lvlName = lvl.rawValue <= MPV_LOG_LEVEL_ERROR.rawValue ? "err" : "warn"
                            PlaybackErrorReporter.shared.recordMpvLog(level: lvlName, prefix: prefix, text: text)
                        } else {
                            let lowerLog = text.lowercased()
                            if lowerLog.contains("http") || lowerLog.contains("opening") || lowerLog.contains("stream ends") || lowerLog.contains("failed") {
                                PlaybackErrorReporter.shared.recordOpenTrace("OPENTRACE \(prefix): \(text)")
                            }
                        }
                        if prefix.hasPrefix("vo") {
                            let lower = text.lowercased()
                            if lower.contains("swapchain") || lower.contains("resize") || lower.contains("reconfig") {
                                self.swapchainCounter.increment()
                            }
                        } else if prefix.hasPrefix("vd") {
                            let lower = text.lowercased()
                            if lower.contains("videotoolbox") || lower.contains("vp9") || lower.contains("hardware decoding") || lower.contains("hwdec") {
                                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !trimmed.isEmpty {
                                    self.vdLogLock.lock()
                                    if self.vdHwdecHint.isEmpty || lower.contains("vp9") || lower.contains("using hardware") || lower.contains("not found") || lower.contains("failed") {
                                        self.vdHwdecHint = String(trimmed.prefix(48))
                                    }
                                    self.vdLogLock.unlock()
                                }
                            }
                        }
                        if text.contains("403") {
                            Task { @MainActor [weak self] in
                                self?.lastUpstreamStatusCode = 403
                            }
                        }
                        if lvl.rawValue <= MPV_LOG_LEVEL_ERROR.rawValue {
                            let clean = text
                                .replacingOccurrences(of: #"https?://\S+"#, with: "<url>", options: .regularExpression)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if !clean.isEmpty {
                                let detail = "\(prefix): \(clean)"
                                Task { @MainActor [weak self] in
                                    guard let self else { return }
                                    self.recentMpvErrors.append(String(detail.prefix(80)))
                                    if self.recentMpvErrors.count > 3 {
                                        self.recentMpvErrors.removeFirst(self.recentMpvErrors.count - 3)
                                    }
                                }
                            }
                        }
                    }

                case MPV_EVENT_FILE_LOADED:
                    E2ETraceBuffer.markPlayerStage(seq: playSeq, stage: .firstByte)
                    E2ETraceBuffer.markPlayerStage(seq: playSeq, stage: .fileLoaded)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.markFirstByteReceived()
                        if self.stageFileLoadedMs < 0 {
                            self.stageFileLoadedMs = self.elapsedMsSinceStartup()
                        }
                    }

                case MPV_EVENT_END_FILE:
                    if let endPtr = event.data?.assumingMemoryBound(to: mpv_event_end_file.self) {
                        let reason = endPtr.pointee.reason
                        let errCode = endPtr.pointee.error
                        if reason == MPV_END_FILE_REASON_ERROR {
                            let errStr = mpv_error_string(errCode).map { String(cString: $0) } ?? "unknown"
                            Task { @MainActor [weak self] in
                                self?.lastMpvErrorCode = errCode
                                self?.lastMpvErrorString = errStr
                                self?.handleEndFileError()
                            }
                        }
                    }

                default:
                    break
                }
            }

            // 事件循环退出后在同一线程安全销毁 mpv 实例（不与 mpv_wait_event 并发）
            mpv_terminate_destroy(handle)
            MpvLifecycleTracker.decrement()
            E2ETraceBuffer.markPlayerStage(seq: playSeq, stage: .destroyed)
            let remain = MpvLifecycleTracker.activeCount
            E2ETraceBuffer.record("mpv.destroyDone(active=\(remain))")
            NSLog("[Player] mpv destroyed cleanly, activeMpv=%d", remain)
        }
    }

    private func handlePropertyChange(
        name: String,
        doubleVal: Double?,
        flagVal: Bool?,
        intVal: Int64?,
        stringVal: String?
    ) {
        guard !isShuttingDown else { return }
        switch name {
        case "time-pos":
            guard !isSeekingInFlight else { return }
            if let v = doubleVal, v.isFinite {
                let effective = isTranscoding ? (transcodeStartOffsetSec + v) : v
                latestRawPositionSeconds = effective
                let now = ProcessInfo.processInfo.systemUptime
                if abs(effective - positionSeconds) >= 0.45 || (now - lastPositionUiPublishTime) >= 0.5 {
                    lastPositionUiPublishTime = now
                    positionSeconds = effective
                }
            }
        case "duration":
            if let v = doubleVal, v.isFinite, v > 0 {
                durationSeconds = v
            }
        case "pause":
            if let v = flagVal {
                isPaused = v
                updateIdleTimer()
            }
        case "paused-for-cache":
            if let v = flagVal {
                isBuffering = v
            }
        case "track-list/count":
            if let handle = mpv {
                reloadTrackListAsync(handle: handle)
            }
        case "video-params/w":
            if let v = intVal { videoWidth = Int(v) }
        case "video-params/h":
            if let v = intVal { videoHeight = Int(v) }
        case "hwdec-current":
            if let s = stringVal {
                hwdecCurrent = s.isEmpty ? "no" : s
            }
        case "video-codec":
            if let s = stringVal, !s.isEmpty {
                videoCodec = s
            }
        case "frame-drop-count":
            if let v = intVal { frameDropCount = Int(v) }
        case "decoder-frame-drop-count":
            if let v = intVal { decoderFrameDropCount = Int(v) }
        case "demuxer-cache-duration":
            guard !isSeekingInFlight else { return }
            if let v = doubleVal, v.isFinite {
                let ahead = max(0, v)
                bufferAheadSeconds = ahead
                let computedEnd = positionSeconds + ahead
                if bufferEndSeconds <= 0 || computedEnd > bufferEndSeconds {
                    bufferEndSeconds = computedEnd
                }
            }
        case "demuxer-cache-time":
            guard !isSeekingInFlight else { return }
            if let v = doubleVal, v.isFinite {
                let candidate = max(positionSeconds, v)
                // 正常播/缓冲期间避免 mpv 关键帧微抖动导致缓冲条轻微倒退
                if candidate >= bufferEndSeconds - 1.5 || candidate < positionSeconds + 2.0 {
                    bufferEndSeconds = max(candidate, bufferEndSeconds >= positionSeconds ? bufferEndSeconds : candidate)
                } else {
                    bufferEndSeconds = candidate
                }
            }
        case "cache-speed":
            if let v = intVal {
                let now = ProcessInfo.processInfo.systemUptime
                let dt = lastSpeedSampleTime > 0 ? min(max(now - lastSpeedSampleTime, 0), 5.0) : 0
                lastSpeedSampleTime = now
                if cacheSpeedBytesPerSec > 0 && dt > 0 {
                    accumulatedDownloadedBytes += Double(cacheSpeedBytesPerSec) * dt
                }
                cacheSpeedBytesPerSec = max(0, v)
                if (now - lastDiagUiPublishTime) >= 0.5 {
                    lastDiagUiPublishTime = now
                    downloadedMB = accumulatedDownloadedBytes / (1024.0 * 1024.0)
                }
            }
        case "sid":
            if let raw = stringVal {
                updateActiveSubtitleState(rawSid: raw)
            }
        default:
            break
        }
    }

    private func handlePlaybackRestart() {
        guard !isShuttingDown else { return }
        pendingDirectSeek = nil
        isSeekingInFlight = false
        seekSettleTimeoutTask?.cancel()
        seekSettleTimeoutTask = nil
        seekProgressReportTask?.cancel()
        seekProgressReportTask = nil
        isLoading = false
        isBuffering = false

        if let handle = mpv {
            if usedResumeZeroReadahead || usedSeekZeroReadahead {
                usedResumeZeroReadahead = false
                usedSeekZeroReadahead = false
                let steady = PlaybackReadaheadPolicy.steadyStateReadaheadSecs(maxCacheEnabled: sessionStore.isPlayerMaxCacheEnabled)
                setMpvStringAsync(handle: handle, name: "demuxer-readahead-secs", value: steady)
            } else if !firstFrameReported && sessionStore.isPlayerMaxCacheEnabled {
                let steady = PlaybackReadaheadPolicy.steadyStateReadaheadSecs(maxCacheEnabled: true)
                setMpvStringAsync(handle: handle, name: "demuxer-readahead-secs", value: steady)
            }
        }

        if firstFrameReported {
            reportSeekTimingIfNeeded()
        }

        if !firstFrameReported {
            firstFrameReported = true
            playbackRestarted = true
            if let server = sessionStore.activeServer { ServerActivityStore.shared.watched(server) }
            markFirstByteReceived()
            noFirstFrameWatchdogTask?.cancel()
            noFirstFrameWatchdogTask = nil
            if stageFirstFrameMs < 0 {
                stageFirstFrameMs = elapsedMsSinceStartup()
            }
            E2ETraceBuffer.markPlayerStage(seq: e2ePlaySeq, stage: .firstFrame)
            reportStartupTimingIfEnabled()
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startupBeginTime)
            startupElapsedSeconds = elapsed
            // 主动在 mpvCommandQueue 上读回真实 hwdec-current 与 video-codec，不依赖初始默认值
            if let handle = mpv {
                let captureOpts = E2ETraceBuffer.isEnabled && !didEmitMpvOpts
                mpvCommandQueue.async { [weak self] in
                    Self.assertNotMainThread("read_hwdec_current_on_restart")
                    let realHwdec = Self.getStringOnQueue(handle: handle, name: "hwdec-current") ?? ""
                    let realCodec = Self.getStringOnQueue(handle: handle, name: "video-codec") ?? ""
                    var optCache = "?"
                    var optCacheSecs = "?"
                    var optMaxBytes = "?"
                    var optReadahead = "?"
                    var optStreamBuf = "?"
                    var optHwdec = "?"
                    var optW = "?"
                    var optH = "?"
                    var optCodec = "?"
                    var optPixfmt = "?"
                    var optFps = "?"
                    var optVdThreads = "?"
                    if captureOpts {
                        optCache = Self.getStringOnQueue(handle: handle, name: "cache") ?? "?"
                        optCacheSecs = Self.getStringOnQueue(handle: handle, name: "cache-secs") ?? "?"
                        optMaxBytes = Self.getStringOnQueue(handle: handle, name: "demuxer-max-bytes") ?? "?"
                        optReadahead = Self.getStringOnQueue(handle: handle, name: "demuxer-readahead-secs") ?? "?"
                        optStreamBuf = Self.getStringOnQueue(handle: handle, name: "stream-buffer-size") ?? "?"
                        optHwdec = Self.getStringOnQueue(handle: handle, name: "hwdec") ?? "?"
                        optW = Self.getStringOnQueue(handle: handle, name: "video-params/w") ?? "?"
                        optH = Self.getStringOnQueue(handle: handle, name: "video-params/h") ?? "?"
                        optCodec = realCodec.isEmpty ? (Self.getStringOnQueue(handle: handle, name: "video-codec") ?? "?") : realCodec
                        optPixfmt = Self.getStringOnQueue(handle: handle, name: "video-params/pixelformat") ?? "?"
                        optFps = Self.getStringOnQueue(handle: handle, name: "container-fps") ?? "?"
                        optVdThreads = Self.getStringOnQueue(handle: handle, name: "vd-lavc-threads") ?? "?"
                    }
                    Task { @MainActor [weak self] in
                        guard let self, !self.isShuttingDown else { return }
                        self.hwdecCurrent = realHwdec.isEmpty ? "no" : realHwdec
                        if !realCodec.isEmpty { self.videoCodec = realCodec }
                        if captureOpts && !self.didEmitMpvOpts {
                            self.didEmitMpvOpts = true
                            let line = "[E2E] MPVOPTS id=\(self.itemId) cache=\(optCache) cache-secs=\(optCacheSecs) demuxer-max-bytes=\(optMaxBytes) demuxer-readahead-secs=\(optReadahead) stream-buffer-size=\(optStreamBuf) hwdec=\(optHwdec) hwdec-current=\(self.hwdecCurrent) w=\(optW) h=\(optH) codec=\(optCodec) pixfmt=\(optPixfmt) fps=\(optFps) vdThreads=\(optVdThreads)"
                            E2ETraceBuffer.recordPlayerDiag(line)
                            self.e2eDiagDump = E2ETraceBuffer.dumpPlayerDiag()
                        }
                        NSLog(
                            "[Player] 起播 %.2f 秒 itemId=%@ transcoding=%@ hwdec=%@ codec=%@ res=%dx%d drops=%d/%d",
                            elapsed, self.itemId, self.isTranscoding ? "yes" : "no", self.hwdecCurrent, self.videoCodec, self.videoWidth, self.videoHeight, self.frameDropCount, self.decoderFrameDropCount
                        )
                    }
                }
            }
            reportStartNonBlocking()
            startPeriodicProgressTimer()
        }
    }

    private func handleEndFileError() {
        guard !isShuttingDown else { return }
        if Http403RetryPolicy.shouldRetryAfterEndFileError(
            lastUpstreamStatusCode: lastUpstreamStatusCode,
            alreadyRetried: alreadyRetried403
        ) {
            alreadyRetried403 = true
            lastUpstreamStatusCode = nil
            NSLog("[Player] Upstream 403 detected for itemId=%@, retrying once with fresh PlaybackInfo", itemId)
            Task {
                await startPlayback(forceFresh: true, reason: .retry403)
            }
            return
        }
        // Q1 兜底：若当前走本地中转且首帧前直接报错，立即切回直连 URL 重试（并上报中转失败现场）
        if isUsingProxyForCurrentLoad && !firstFrameReported && !didFallbackDirectOnce {
            fallbackToDirectPlayback(reason: "proxy_end_file_\(lastMpvErrorCode)")
            return
        }
        let detailJoined = recentMpvErrors.joined(separator: " | ")
        let rawError = detailJoined.isEmpty
            ? "mpv_error(\(lastMpvErrorCode)): \(lastMpvErrorString)"
            : "mpv_error(\(lastMpvErrorCode)): \(lastMpvErrorString) [\(detailJoined)]"
        let lowerErr = rawError.lowercased()
        let isNetworkError =
            lowerErr.contains("tls")
            || lowerErr.contains("timed out")
            || lowerErr.contains("timeout")
            || lowerErr.contains("connection reset")
            || lowerErr.contains("broken pipe")
            || lowerErr.contains("failed to open")
            || lowerErr.contains("http/1.1 5")
            || lowerErr.contains("500 ")
            || lowerErr.contains("502 ")
            || lowerErr.contains("503 ")
            || lowerErr.contains("504 ")
            || lastMpvErrorCode == -13
            || (lastUpstreamStatusCode ?? 0) >= 500
        if !firstFrameReported && isNetworkError && networkRetryCount < 1 {
            networkRetryCount += 1
            lastUpstreamStatusCode = nil
            recentMpvErrors.removeAll()
            NSLog("[Player] Loadfile network error for itemId=%@ (retry=%d): %@, retrying in 1s with fresh PlaybackInfo", itemId, networkRetryCount, rawError)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !self.isShuttingDown else { return }
                await self.startPlayback(forceFresh: true, reason: .other)
            }
            return
        }
        proxyFirstByteWatchdogTask?.cancel()
        proxyFirstByteWatchdogTask = nil
        noFirstFrameWatchdogTask?.cancel()
        noFirstFrameWatchdogTask = nil
        isLoading = false
        isBuffering = false
        diagLastError = rawError
        errorMessage = "播放失败"
        reportPlaybackFailureIfNeeded(
            trigger: "end_file_error",
            detail: "reason=error code=\(lastMpvErrorCode) \(rawError)",
            forceReport: false
        )
    }

    // MARK: - 轨道与默认字幕选择（全部在 mpvCommandQueue 后台读取，零主线程阻塞）

    private func reloadTrackListAsync(handle: OpaquePointer) {
        mpvCommandQueue.async { [weak self] in
            Self.assertNotMainThread("reloadTrackList")
            var count: Int64 = 0
            guard mpv_get_property(handle, "track-list/count", MPV_FORMAT_INT64, &count) >= 0, count > 0 else {
                return
            }
            var audios: [TrackOption] = []
            var subs: [TrackOption] = []
            for idx in 0..<Int(count) {
                let type = Self.getStringOnQueue(handle: handle, name: "track-list/\(idx)/type") ?? ""
                var trackId: Int64 = 0
                mpv_get_property(handle, "track-list/\(idx)/id", MPV_FORMAT_INT64, &trackId)
                let title = Self.getStringOnQueue(handle: handle, name: "track-list/\(idx)/title") ?? ""
                let lang = Self.getStringOnQueue(handle: handle, name: "track-list/\(idx)/lang")
                let codec = Self.getStringOnQueue(handle: handle, name: "track-list/\(idx)/codec")
                var selFlag: Int32 = 0
                mpv_get_property(handle, "track-list/\(idx)/selected", MPV_FORMAT_FLAG, &selFlag)
                var extFlag: Int32 = 0
                mpv_get_property(handle, "track-list/\(idx)/external", MPV_FORMAT_FLAG, &extFlag)

                let opt = TrackOption(
                    id: Int(trackId),
                    title: title.isEmpty ? "轨道 #\(trackId)" : title,
                    language: lang,
                    isExternal: extFlag != 0,
                    isSelected: selFlag != 0,
                    codec: codec
                )
                if type == "audio" {
                    audios.append(opt)
                } else if type == "sub" {
                    subs.append(opt)
                }
            }
            let rawSid = Self.getStringOnQueue(handle: handle, name: "sid") ?? "no"
            Task { @MainActor [weak self] in
                guard let self, !self.isShuttingDown else { return }
                self.audioTracks = audios
                self.subtitleTracks = subs
                self.updateActiveSubtitleState(rawSid: rawSid)
                self.applySubtitlePreferenceIfNeeded()
            }
        }
    }

    private func applySubtitlePreferenceIfNeeded() {
        guard !appliedDefaultSubtitle, !subtitleTracks.isEmpty, let handle = mpv, !isShuttingDown else { return }
        appliedDefaultSubtitle = true
        switch sessionStore.subtitlePreference {
        case .off:
            setMpvStringAsync(handle: handle, name: "sid", value: "no")
            updateActiveSubtitleState(rawSid: "no")
        case .chinese:
            if let preferred = SubtitleSelector.selectDefaultChineseSubtitle(subtitleTracks) {
                let sidStr = String(preferred.id)
                setMpvStringAsync(handle: handle, name: "sid", value: sidStr)
                updateActiveSubtitleState(rawSid: sidStr)
            }
        case .original:
            break
        }
    }

    private func updateActiveSubtitleState(rawSid: String) {
        activeSubtitleId = rawSid.isEmpty ? "no" : rawSid
        if let sidInt = Int(activeSubtitleId),
           let track = subtitleTracks.first(where: { $0.id == sidInt }) {
            isChineseSubtitleSelected = SubtitleSelector.isChineseSubtitle(track)
        } else {
            isChineseSubtitleSelected = false
        }
    }

    // MARK: - 进度上报与后台暂停（§6.4 & 问题 B）

    private func currentReportRequest(paused: Bool) -> PlaybackReportRequest {
        PlaybackReportRequest(
            itemId: itemId,
            mediaSourceId: activeMediaSourceId,
            playSessionId: activePlaySessionId,
            positionTicks: TimeTicks.secondsToTicks(max(positionSeconds, latestRawPositionSeconds)),
            isPaused: paused
        )
    }

    private func reportStartNonBlocking() {
        let report = currentReportRequest(paused: isPaused)
        guard !report.mediaSourceId.isEmpty else { return }
        didReportPlaying = true
        let client = apiClient
        Task.detached(priority: .utility) {
            try? await client.reportPlaybackStart(report)
        }
    }

    private func startPeriodicProgressTimer() {
        progressTimerTask?.cancel()
        progressTimerTask = Task { [weak self] in
            var tickCount = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self, !self.isShuttingDown else { return }
                tickCount += 1
                self.sampleDownloadStatsAsync()
                if tickCount % 5 == 0 {
                    self.reportProgressIfAllowed(isEvent: false)
                }
            }
        }
    }

    /// 每秒在 mpvCommandQueue 采样一次 cache-speed 与 demuxer-cache-state/fw-bytes，精确统计 downloadedMB；
    /// 上一次未完成时直接跳过，杜绝队列堆积。
    private func sampleDownloadStatsAsync() {
        guard let handle = mpv, !isShuttingDown, !isSamplingStats else { return }
        isSamplingStats = true
        let shouldPTrace = E2ETraceBuffer.isEnabled && ptraceCount < 20
        if shouldPTrace {
            ptraceCount += 1
        }
        let captureDiagOverlay = isDiagOverlayVisible
        let traceItemId = itemId
        let traceSeq = e2ePlaySeq
        let traceStart = startupBeginTime
        mpvCommandQueue.async { [weak self] in
            Self.assertNotMainThread("sampleDownloadStats")
            var speed: Int64 = 0
            _ = mpv_get_property(handle, "cache-speed", MPV_FORMAT_INT64, &speed)
            var fwBytes: Int64 = 0
            _ = mpv_get_property(handle, "demuxer-cache-state/fw-bytes", MPV_FORMAT_INT64, &fwBytes)
            if speed > 0 || fwBytes > 0 {
                E2ETraceBuffer.markPlayerStage(seq: traceSeq, stage: .firstByte)
            }
            if shouldPTrace {
                var posVal: Double = -1
                let posOk = mpv_get_property(handle, "time-pos", MPV_FORMAT_DOUBLE, &posVal) >= 0 && posVal.isFinite
                var pfcFlag: Int32 = 0
                _ = mpv_get_property(handle, "paused-for-cache", MPV_FORMAT_FLAG, &pfcFlag)
                var cacheDurVal: Double = -1
                let cdOk = mpv_get_property(handle, "demuxer-cache-duration", MPV_FORMAT_DOUBLE, &cacheDurVal) >= 0 && cacheDurVal.isFinite
                var coreIdleFlag: Int32 = 0
                _ = mpv_get_property(handle, "core-idle", MPV_FORMAT_FLAG, &coreIdleFlag)
                var eofFlag: Int32 = 0
                _ = mpv_get_property(handle, "eof-reached", MPV_FORMAT_FLAG, &eofFlag)
                var vfFpsVal: Double = -1
                let vfFpsOk = mpv_get_property(handle, "estimated-vf-fps", MPV_FORMAT_DOUBLE, &vfFpsVal) >= 0 && vfFpsVal.isFinite
                var decDropVal: Int64 = 0
                _ = mpv_get_property(handle, "decoder-frame-drop-count", MPV_FORMAT_INT64, &decDropVal)
                var voDropVal: Int64 = 0
                _ = mpv_get_property(handle, "frame-drop-count", MPV_FORMAT_INT64, &voDropVal)
                let tElapsed = max(0, ProcessInfo.processInfo.systemUptime - traceStart)
                let posStr = posOk ? String(format: "%.2f", posVal) : "-1"
                let cdStr = cdOk ? String(format: "%.2f", cacheDurVal) : "-1"
                let vfFpsStr = vfFpsOk ? String(format: "%.1f", vfFpsVal) : "-1"
                let speedKBs = speed / 1024
                let line = String(
                    format: "[E2E] PTRACE id=%@ seq=%d t=%.1f pos=%@ pausedForCache=%@ cacheDur=%@ fwBytes=%lld speedKBs=%lld coreIdle=%@ eofReached=%@ vfFps=%@ decDrop=%lld voDrop=%lld",
                    traceItemId,
                    traceSeq,
                    tElapsed,
                    posStr,
                    pfcFlag != 0 ? "yes" : "no",
                    cdStr,
                    fwBytes,
                    speedKBs,
                    coreIdleFlag != 0 ? "yes" : "no",
                    eofFlag != 0 ? "yes" : "no",
                    vfFpsStr,
                    decDropVal,
                    voDropVal
                )
                E2ETraceBuffer.recordPlayerDiag(line)
            }
            var extDiag: [String: String]? = nil
            if captureDiagOverlay {
                func fmtDouble(_ name: String, _ digits: Int) -> String {
                    var v: Double = 0
                    let rc = mpv_get_property(handle, name, MPV_FORMAT_DOUBLE, &v)
                    if rc >= 0, v.isFinite {
                        return String(format: "%.\(digits)f", v)
                    }
                    if let s = Self.getStringOnQueue(handle: handle, name: name), let dv = Double(s), dv.isFinite {
                        return String(format: "%.\(digits)f", dv)
                    }
                    return "na(\(rc))"
                }
                func fmtInt(_ name: String) -> String {
                    var v: Int64 = 0
                    let rc = mpv_get_property(handle, name, MPV_FORMAT_INT64, &v)
                    guard rc >= 0 else { return "na(\(rc))" }
                    return String(v)
                }
                func fmtStr(_ name: String) -> String {
                    let s = Self.getStringOnQueue(handle: handle, name: name) ?? ""
                    return s.isEmpty ? "-" : s
                }
                let decoderDesc = fmtStr("current-tracks/video/decoder-desc")
                let videoFmt = fmtStr("video-format")
                let resolvedDecoder = (decoderDesc != "-") ? decoderDesc : videoFmt
                extDiag = [
                    "estimated-vf-fps": fmtDouble("estimated-vf-fps", 2),
                    "container-fps": fmtDouble("container-fps", 2),
                    "avsync": fmtDouble("avsync", 4),
                    "vo-delayed-frame-count": fmtInt("vo-delayed-frame-count"),
                    "video-sync": fmtStr("video-sync"),
                    "current-vo": fmtStr("current-vo"),
                    "gpu-api": fmtStr("gpu-api"),
                    "hwdec-interop": fmtStr("hwdec-interop"),
                    "video-decoder": resolvedDecoder,
                ]
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSamplingStats = false
                guard !self.isShuttingDown else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let dt = self.lastSpeedSampleTime > 0 ? min(max(now - self.lastSpeedSampleTime, 0), 3.0) : 1.0
                self.lastSpeedSampleTime = now
                self.cacheSpeedBytesPerSec = max(0, speed)
                if speed > 0 {
                    self.accumulatedDownloadedBytes += Double(speed) * dt
                    self.markFirstByteReceived()
                } else if fwBytes > 0 {
                    self.markFirstByteReceived()
                }
                let effectiveBytes = max(self.accumulatedDownloadedBytes, Double(max(0, fwBytes)))
                self.downloadedMB = effectiveBytes / (1024.0 * 1024.0)
                if let extDiag {
                    self.diagEstVfFps = extDiag["estimated-vf-fps"] ?? "-"
                    self.diagContainerFps = extDiag["container-fps"] ?? "-"
                    self.diagAvsync = extDiag["avsync"] ?? "-"
                    self.diagVoDelayedFrames = extDiag["vo-delayed-frame-count"] ?? "-"
                    self.diagVideoSync = extDiag["video-sync"] ?? "-"
                    self.diagCurrentVo = extDiag["current-vo"] ?? "-"
                    self.diagGpuApi = extDiag["gpu-api"] ?? "-"
                    self.diagHwdecInterop = extDiag["hwdec-interop"] ?? "-"
                    self.diagVideoDecoder = extDiag["video-decoder"] ?? "-"
                    self.diagSwapchainRebuildCount = self.swapchainCounter.value
                    self.diagVp9HwSupported = LgVideoToolboxProbe.vp9HardwareSupported
                    self.vdLogLock.lock()
                    let vdHint = self.vdHwdecHint
                    self.vdLogLock.unlock()
                    let symFlag = LgVideoToolboxProbe.ffmpegHasVp9VtSymbol ? "sym=有" : "sym=无"
                    self.diagVp9VtHwaccel = vdHint.isEmpty ? symFlag : "\(symFlag) · \(vdHint)"
                    self.diagMemoryMB = LgMemoryMetrics.currentPhysFootprintMB()
                }
                if E2ETraceBuffer.isEnabled {
                    self.e2eDiagDump = E2ETraceBuffer.dumpPlayerDiag()
                }
            }
        }
    }

    private func reportProgressIfAllowed(isEvent: Bool) {
        guard firstFrameReported, !activeMediaSourceId.isEmpty else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let allowed = isEvent ? progressPolicy.shouldReportEvent(nowMs: nowMs) : progressPolicy.shouldReportPeriodic(nowMs: nowMs)
        guard allowed else { return }
        let report = currentReportRequest(paused: isPaused)
        let client = apiClient
        Task.detached(priority: .utility) {
            try? await client.reportPlaybackProgress(report)
        }
    }

    private func handleEnterBackground() {
        guard !isShuttingDown, !isPaused else { return }
        if isPictureInPictureActive {
            return
        }
        if autoPipEnabled {
            backgroundPauseCheckTask?.cancel()
            backgroundPauseCheckTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled, let self, !self.isShuttingDown else { return }
                if !self.isPictureInPictureActive && !self.isPaused {
                    self.setPaused(true)
                }
            }
            return
        }
        setPaused(true)
    }

    // MARK: - 异步 mpv 封装（严禁在主线程直接调用任何 mpv_）

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }

    private func setMpvFlagAsync(handle: OpaquePointer, name: String, value: Bool) {
        mpvCommandQueue.async {
            Self.assertNotMainThread("mpv_set_property_async(\(name))")
            var flag: Int32 = value ? 1 : 0
            mpv_set_property_async(handle, 0, name, MPV_FORMAT_FLAG, &flag)
        }
    }

    private func setMpvStringAsync(handle: OpaquePointer, name: String, value: String) {
        mpvCommandQueue.async {
            Self.setStringAsyncOnQueue(handle: handle, name: name, value: value)
        }
    }

    private func executeMpvCommandAsync(handle: OpaquePointer, args: [String]) {
        mpvCommandQueue.async {
            Self.executeCommandAsyncOnQueue(handle: handle, args: args)
        }
    }

    private nonisolated static func setStringAsyncOnQueue(handle: OpaquePointer, name: String, value: String) {
        assertNotMainThread("mpv_set_property_async(\(name))")
        value.withCString { cStr in
            var ptr: UnsafePointer<CChar>? = cStr
            mpv_set_property_async(handle, 0, name, MPV_FORMAT_STRING, &ptr)
        }
    }

    private nonisolated static func executeCommandAsyncOnQueue(handle: OpaquePointer, args: [String]) {
        assertNotMainThread("mpv_command_async(\(args.first ?? ""))")
        var cArgs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        cArgs.append(nil)
        defer {
            for ptr in cArgs where ptr != nil {
                free(ptr)
            }
        }
        cArgs.withUnsafeMutableBufferPointer { buf in
            let constPtr = UnsafeMutableRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
            _ = mpv_command_async(handle, 0, constPtr)
        }
    }

    private nonisolated static func getStringOnQueue(handle: OpaquePointer, name: String) -> String? {
        assertNotMainThread("mpv_get_property_string(\(name))")
        guard let ptr = mpv_get_property_string(handle, name) else { return nil }
        defer { mpv_free(ptr) }
        return String(cString: ptr)
    }
}

