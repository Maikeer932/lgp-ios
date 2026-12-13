import AVFoundation
import Foundation
import Libmpv
import QuartzCore
import UIKit

/// T6 播放器核心控制器（libmpv 直连，1:1 照抄安卓 PlayerController.kt & §6.1 / §6.3 / §6.4）。
@MainActor
final class MpvPlayerController: ObservableObject {
    @Published var isLoading: Bool = true
    @Published var isBuffering: Bool = false
    @Published var isPaused: Bool = false
    @Published var positionSeconds: Double = 0
    @Published var durationSeconds: Double = 0
    @Published var videoWidth: Int = 0
    @Published var videoHeight: Int = 0
    @Published var audioTracks: [TrackOption] = []
    @Published var subtitleTracks: [TrackOption] = []
    @Published var playbackRestarted: Bool = false
    @Published var startupElapsedSeconds: Double = 0
    @Published var activeSubtitleId: String = "no"
    @Published var isChineseSubtitleSelected: Bool = false
    @Published var errorMessage: String? = nil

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

    private var mpv: OpaquePointer?
    private let mpvQueue = DispatchQueue(label: "com.liuguang.player.mpv.events", qos: .userInitiated)
    private var isShuttingDown = false
    private var attachedLayer: CAMetalLayer?

    private var activeMediaSourceId: String = ""
    private var activePlaySessionId: String = ""
    private var isTranscoding: Bool = false
    private var baseTranscodingUrl: String? = nil
    private var transcodeStartOffsetSec: Double = 0

    private var startupBeginTime: TimeInterval = 0
    private var firstFrameReported: Bool = false
    private var usedResumeZeroReadahead: Bool = false
    private var alreadyRetried403: Bool = false
    private var lastUpstreamStatusCode: Int? = nil
    private var lastMpvErrorCode: Int32 = 0
    private var recentMpvErrors: [String] = []
    private var appliedDefaultSubtitle: Bool = false

    private var lastPositionUiPublishTime: TimeInterval = 0
    private var latestRawPositionSeconds: Double = 0

    private let progressPolicy = ProgressReportPolicy()
    private var progressTimerTask: Task<Void, Never>?
    private var transcodeSeekTask: Task<Void, Never>?
    private var subtitleDownloadTask: Task<Void, Never>?
    private var backgroundObserver: NSObjectProtocol?

    init(
        apiClient: EmbyApiClient,
        sessionStore: SessionStore,
        itemId: String,
        title: String,
        resumeTicks: Int64 = 0,
        isJoiningWatchRoom: Bool = false
    ) {
        self.apiClient = apiClient
        self.sessionStore = sessionStore
        self.itemId = itemId
        self.title = title
        self.initialResumeTicks = resumeTicks
        self.isJoiningWatchRoom = isJoiningWatchRoom

        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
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
            Self.sendQuitCommand(to: handle)
        }
    }

    func attachLayerAndStart(_ layer: CAMetalLayer) {
        guard attachedLayer == nil, !isShuttingDown else { return }
        attachedLayer = layer
        startupBeginTime = ProcessInfo.processInfo.systemUptime
        configureAudioSession()

        // 主线程仅取 CAMetalLayer 指针与轻量配置，mpv_create + 40+ 参数 + mpv_initialize 全部放后台队列，避免冻住主线程
        let wid = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        let decodeMode = sessionStore.decodeMode
        let caPath = Bundle.main.path(forResource: "cacert", ofType: "pem")
        initMpvAsyncAndRunLoop(wid: wid, decodeMode: decodeMode, caPath: caPath)
    }

    func retry() {
        errorMessage = nil
        alreadyRetried403 = false
        lastUpstreamStatusCode = nil
        startupBeginTime = ProcessInfo.processInfo.systemUptime
        Task {
            await startPlayback(forceFresh: true, reason: .startPlayback)
        }
    }

    func togglePlayPause() {
        setPaused(!isPaused)
    }

    func setPaused(_ paused: Bool) {
        guard let mpv else { return }
        var flag: Int32 = paused ? 1 : 0
        mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &flag)
        isPaused = paused
        reportProgressIfAllowed(isEvent: true)
    }

    func seek(toSeconds targetSec: Double) {
        let clamped = max(0, durationSeconds > 0 ? min(targetSec, durationSeconds) : targetSec)
        positionSeconds = clamped
        if isTranscoding, let baseUrl = baseTranscodingUrl {
            // 转码模式下 500ms 防抖重新加载 StartTimeTicks
            transcodeSeekTask?.cancel()
            transcodeSeekTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled, let self else { return }
                let ticks = TimeTicks.secondsToTicks(clamped)
                self.transcodeStartOffsetSec = clamped
                let nextUrl = PlaybackStreamResolver.applyStartTimeTicks(url: baseUrl, startTimeTicks: ticks)
                self.loadUrlIntoMpv(url: nextUrl, startSec: 0)
                self.reportProgressIfAllowed(isEvent: true)
            }
        } else {
            guard let mpv else { return }
            let targetStr = String(format: "%.3f", clamped)
            executeMpvCommand(["seek", targetStr, "absolute+keyframes"])
            reportProgressIfAllowed(isEvent: true)
        }
    }

    func selectSubtitleTrack(id: Int?) {
        guard let mpv else { return }
        if let id {
            mpv_set_property_string(mpv, "sid", String(id))
        } else {
            mpv_set_property_string(mpv, "sid", "no")
        }
        reloadTrackList()
        reportProgressIfAllowed(isEvent: true)
    }

    func selectAudioTrack(id: Int) {
        guard let mpv else { return }
        mpv_set_property_string(mpv, "aid", String(id))
        reloadTrackList()
        reportProgressIfAllowed(isEvent: true)
    }

    func shutdown() {
        guard !isShuttingDown else { return }
        isShuttingDown = true

        progressTimerTask?.cancel()
        transcodeSeekTask?.cancel()
        subtitleDownloadTask?.cancel()

        let report = currentReportRequest(paused: true)
        let wasTranscoding = isTranscoding
        let sessionId = activePlaySessionId
        let client = apiClient

        if firstFrameReported && !report.mediaSourceId.isEmpty {
            Task.detached(priority: .utility) {
                try? await client.reportPlaybackStopped(report)
                if wasTranscoding && !sessionId.isEmpty {
                    await client.stopActiveEncodings(playSessionId: sessionId)
                }
            }
        } else if wasTranscoding && !sessionId.isEmpty {
            Task.detached(priority: .utility) {
                await client.stopActiveEncodings(playSessionId: sessionId)
            }
        }

        if let handle = mpv {
            mpv = nil
            // 发 quit 命令唤醒并终止事件循环，由事件循环线程收到 MPV_EVENT_SHUTDOWN 后自行 mpv_terminate_destroy
            Self.sendQuitCommand(to: handle)
        }
    }

    private nonisolated static func sendQuitCommand(to handle: OpaquePointer) {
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

    // MARK: - 起播流程（§6.1）

    private func startPlayback(forceFresh: Bool, reason: PlaybackInfoReason) async {
        guard let active = sessionStore.activeServer, active.hasValidSession else {
            isLoading = false
            errorMessage = "登录状态已失效，请重新登录"
            return
        }

        isLoading = true
        errorMessage = nil
        firstFrameReported = false
        appliedDefaultSubtitle = false
        progressPolicy.reset()

        do {
            let info = try await apiClient.getPlaybackInfo(
                userId: active.userId,
                itemId: itemId,
                reason: reason
            )
            guard !isShuttingDown else { return }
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

            // 续播起播预读设为 0，首次 playback-restart 后恢复 5
            let initialReadahead = PlaybackReadaheadPolicy.initialReadaheadSecs(startPositionSec: startSec)
            usedResumeZeroReadahead = (initialReadahead == PlaybackReadaheadPolicy.resumeInitialReadaheadSecs)
            recentMpvErrors.removeAll()
            if let mpv {
                mpv_set_property_string(mpv, "demuxer-readahead-secs", initialReadahead)
                let authHeader = sessionStore.currentAuthHeader()
                // 用 MPV_FORMAT_NODE_ARRAY 原样设置单条 HTTP 头，避免 Device="iPhone17,1" 等逗号被 mpv 拆分
                MpvHeaderPropertyHelper.setSingleHttpHeader(mpv, headerLine: "X-Emby-Authorization: \(authHeader)")
            }

            let mpvStartSec = resolved.isTranscoding ? 0 : startSec
            loadUrlIntoMpv(url: resolved.url, startSec: mpvStartSec)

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
        } catch let err as ApiError {
            isLoading = false
            if err.statusCode == 401 {
                errorMessage = "登录状态已失效，请重新登录"
            } else if err.statusCode == 403 {
                errorMessage = err.serverMessage.isEmpty ? "无权播放该影片" : err.serverMessage
            } else {
                errorMessage = err.serverMessage.isEmpty ? "网络异常，点击重试" : err.serverMessage
            }
        } catch {
            isLoading = false
            errorMessage = "网络异常，点击重试"
        }
    }

    private func loadUrlIntoMpv(url: String, startSec: Double) {
        guard let mpv else { return }
        if startSec > 0 {
            let startStr = String(format: "%.3f", startSec)
            mpv_set_property_string(mpv, "start", startStr)
        } else {
            mpv_set_property_string(mpv, "start", "none")
        }
        executeMpvCommand(["loadfile", url, "replace"])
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
                    self.executeMpvCommand(["sub-add", localURL.path, "auto", spec.title, spec.language ?? ""])
                    self.reloadTrackList()
                    self.applySubtitlePreferenceIfNeeded()
                }
            }
        }
    }

    // MARK: - libmpv 后台初始化与事件循环（§6.3 & 问题 11.2）

    private func initMpvAsyncAndRunLoop(wid: Int64, decodeMode: DecodeModeOption, caPath: String?) {
        mpvQueue.async { [weak self] in
            guard let self else { return }
            guard let handle = mpv_create() else {
                Task { @MainActor [weak self] in
                    self?.isLoading = false
                    self?.errorMessage = "播放器内核初始化失败"
                }
                return
            }
            MpvLifecycleTracker.increment()

            // §6.3 通用性能与缓存参数
            mpv_set_option_string(handle, "profile", "fast")
            mpv_set_option_string(handle, "scale", "bilinear")
            mpv_set_option_string(handle, "dscale", "bilinear")
            mpv_set_option_string(handle, "cscale", "bilinear")
            mpv_set_option_string(handle, "deband", "no")
            mpv_set_option_string(handle, "interpolation", "no")
            mpv_set_option_string(handle, "video-sync", "audio")
            mpv_set_option_string(handle, "framedrop", "vo")
            mpv_set_option_string(handle, "vd-lavc-dr", "yes")

            mpv_set_option_string(handle, "demuxer-readahead-secs", "5")
            mpv_set_option_string(handle, "demuxer-lavf-probesize", "2097152")
            mpv_set_option_string(handle, "demuxer-lavf-analyzeduration", "1.5")
            mpv_set_option_string(handle, "cache-pause-initial", "no")
            mpv_set_option_string(handle, "cache", "yes")
            mpv_set_option_string(handle, "cache-on-disk", "no")
            mpv_set_option_string(handle, "demuxer-max-bytes", "64MiB")
            mpv_set_option_string(handle, "demuxer-max-back-bytes", "32MiB")

            mpv_set_option_string(handle, "network-timeout", "20")
            mpv_set_option_string(handle, "tls-verify", "yes")
            if let caPath {
                mpv_set_option_string(handle, "tls-ca-file", caPath)
            }
            mpv_set_option_string(handle, "audio-pitch-correction", "yes")

            mpv_set_option_string(handle, "sub-auto", "no")
            mpv_set_option_string(handle, "sub-font", "PingFang SC")
            mpv_set_option_string(handle, "sub-scale-with-window", "yes")
            mpv_set_option_string(handle, "sub-back-color", "#00000000")
            mpv_set_option_string(handle, "keep-open", "yes")
            mpv_set_option_string(handle, "save-position-on-quit", "no")

            // iOS Metal / MoltenVK；模拟器用软解 hwdec=no，真机照常用 videotoolbox
            var widVal = wid
            mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &widVal)
            mpv_set_option_string(handle, "vo", "gpu-next")
            mpv_set_option_string(handle, "gpu-api", "vulkan")
            mpv_set_option_string(handle, "gpu-context", "moltenvk")
            #if targetEnvironment(simulator)
            let hwdec = "no"
            #else
            let hwdec = (decodeMode == .software) ? "no" : "videotoolbox"
            #endif
            mpv_set_option_string(handle, "hwdec", hwdec)
            mpv_set_option_string(handle, "hwdec-codecs", "all")

            mpv_request_log_messages(handle, "warn")

            let initStatus = mpv_initialize(handle)
            if initStatus < 0 {
                mpv_terminate_destroy(handle)
                MpvLifecycleTracker.decrement()
                Task { @MainActor [weak self] in
                    self?.isLoading = false
                    self?.errorMessage = "播放器内核启动失败 (\(initStatus))"
                }
                return
            }

            mpv_observe_property(handle, 1, "time-pos", MPV_FORMAT_DOUBLE)
            mpv_observe_property(handle, 2, "duration", MPV_FORMAT_DOUBLE)
            mpv_observe_property(handle, 3, "pause", MPV_FORMAT_FLAG)
            mpv_observe_property(handle, 4, "paused-for-cache", MPV_FORMAT_FLAG)
            mpv_observe_property(handle, 5, "track-list/count", MPV_FORMAT_INT64)
            mpv_observe_property(handle, 6, "video-params/w", MPV_FORMAT_INT64)
            mpv_observe_property(handle, 7, "video-params/h", MPV_FORMAT_INT64)

            // 切回主线程挂载 handle 并开始起播；若用户在初始化期间已退出则直接发 quit 销毁
            Task { @MainActor [weak self] in
                guard let self else {
                    Self.sendQuitCommand(to: handle)
                    return
                }
                if self.isShuttingDown {
                    Self.sendQuitCommand(to: handle)
                    return
                }
                self.mpv = handle
                await self.startPlayback(forceFresh: false, reason: .startPlayback)
            }

            // 当前 mpvQueue 线程直接进入事件循环，收到 MPV_EVENT_SHUTDOWN 后退出并就地销毁
            var lastTimePosDispatch: TimeInterval = 0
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
                        if name == "time-pos" {
                            let now = ProcessInfo.processInfo.systemUptime
                            if (now - lastTimePosDispatch) < 0.45 {
                                continue
                            }
                            lastTimePosDispatch = now
                        }
                        let fmt = prop.format
                        var doubleVal: Double? = nil
                        var flagVal: Bool? = nil
                        var intVal: Int64? = nil
                        if fmt == MPV_FORMAT_DOUBLE, let d = prop.data?.assumingMemoryBound(to: Double.self) {
                            doubleVal = d.pointee
                        } else if fmt == MPV_FORMAT_FLAG, let f = prop.data?.assumingMemoryBound(to: Int32.self) {
                            flagVal = (f.pointee != 0)
                        } else if fmt == MPV_FORMAT_INT64, let i = prop.data?.assumingMemoryBound(to: Int64.self) {
                            intVal = i.pointee
                        }
                        Task { @MainActor [weak self] in
                            self?.handlePropertyChange(name: name, doubleVal: doubleVal, flagVal: flagVal, intVal: intVal)
                        }
                    }

                case MPV_EVENT_PLAYBACK_RESTART:
                    Task { @MainActor [weak self] in
                        self?.handlePlaybackRestart()
                    }

                case MPV_EVENT_LOG_MESSAGE:
                    if let msgPtr = event.data?.assumingMemoryBound(to: mpv_event_log_message.self) {
                        let prefix = msgPtr.pointee.prefix.map { String(cString: $0) } ?? ""
                        let text = msgPtr.pointee.text.map { String(cString: $0) } ?? ""
                        let lvl = msgPtr.pointee.log_level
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

                case MPV_EVENT_END_FILE:
                    if let endPtr = event.data?.assumingMemoryBound(to: mpv_event_end_file.self) {
                        let reason = endPtr.pointee.reason
                        let errCode = endPtr.pointee.error
                        if reason == MPV_END_FILE_REASON_ERROR {
                            Task { @MainActor [weak self] in
                                self?.lastMpvErrorCode = errCode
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
            NSLog("[Player] mpv destroyed cleanly, activeMpv=%d", MpvLifecycleTracker.activeCount)
        }
    }

    private func handlePropertyChange(name: String, doubleVal: Double?, flagVal: Bool?, intVal: Int64?) {
        guard !isShuttingDown else { return }
        switch name {
        case "time-pos":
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
            }
        case "paused-for-cache":
            if let v = flagVal {
                isBuffering = v
            }
        case "track-list/count":
            reloadTrackList()
            applySubtitlePreferenceIfNeeded()
        case "video-params/w":
            if let v = intVal { videoWidth = Int(v) }
        case "video-params/h":
            if let v = intVal { videoHeight = Int(v) }
        default:
            break
        }
    }

    private func handlePlaybackRestart() {
        guard !isShuttingDown else { return }
        isLoading = false
        isBuffering = false

        if usedResumeZeroReadahead, let mpv {
            usedResumeZeroReadahead = false
            let steady = PlaybackReadaheadPolicy.steadyStateReadaheadSecs(maxCacheEnabled: false)
            mpv_set_property_string(mpv, "demuxer-readahead-secs", steady)
        }

        if !firstFrameReported {
            firstFrameReported = true
            playbackRestarted = true
            let elapsed = max(0, ProcessInfo.processInfo.systemUptime - startupBeginTime)
            startupElapsedSeconds = elapsed
            NSLog("[Player] 起播 %.2f 秒 itemId=%@ transcoding=%@", elapsed, itemId, isTranscoding ? "yes" : "no")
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
        isLoading = false
        isBuffering = false
        let errStr = mpv_error_string(lastMpvErrorCode).map { String(cString: $0) } ?? "unknown"
        let detailJoined = recentMpvErrors.joined(separator: " | ")
        if detailJoined.isEmpty {
            errorMessage = "mpv_error(\(lastMpvErrorCode)): \(errStr)"
        } else {
            errorMessage = "mpv_error(\(lastMpvErrorCode)): \(errStr) [\(detailJoined)]"
        }
    }

    // MARK: - 轨道与默认字幕选择

    private func reloadTrackList() {
        guard let mpv else { return }
        var count: Int64 = 0
        guard mpv_get_property(mpv, "track-list/count", MPV_FORMAT_INT64, &count) >= 0, count > 0 else {
            return
        }
        var audios: [TrackOption] = []
        var subs: [TrackOption] = []
        for idx in 0..<Int(count) {
            let type = getMpvString("track-list/\(idx)/type") ?? ""
            var trackId: Int64 = 0
            mpv_get_property(mpv, "track-list/\(idx)/id", MPV_FORMAT_INT64, &trackId)
            let title = getMpvString("track-list/\(idx)/title") ?? ""
            let lang = getMpvString("track-list/\(idx)/lang")
            let codec = getMpvString("track-list/\(idx)/codec")
            var selFlag: Int32 = 0
            mpv_get_property(mpv, "track-list/\(idx)/selected", MPV_FORMAT_FLAG, &selFlag)
            var extFlag: Int32 = 0
            mpv_get_property(mpv, "track-list/\(idx)/external", MPV_FORMAT_FLAG, &extFlag)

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
        audioTracks = audios
        subtitleTracks = subs
        syncActiveSubtitleState()
    }

    private func applySubtitlePreferenceIfNeeded() {
        guard !appliedDefaultSubtitle, !subtitleTracks.isEmpty, let mpv else { return }
        appliedDefaultSubtitle = true
        switch sessionStore.subtitlePreference {
        case .off:
            mpv_set_property_string(mpv, "sid", "no")
        case .chinese:
            if let preferred = SubtitleSelector.selectDefaultChineseSubtitle(subtitleTracks) {
                mpv_set_property_string(mpv, "sid", String(preferred.id))
            }
        case .original:
            break
        }
        syncActiveSubtitleState()
    }

    private func syncActiveSubtitleState() {
        let rawSid = getMpvString("sid") ?? "no"
        activeSubtitleId = rawSid.isEmpty ? "no" : rawSid
        if let sidInt = Int(activeSubtitleId),
           let track = subtitleTracks.first(where: { $0.id == sidInt }) {
            isChineseSubtitleSelected = SubtitleSelector.isChineseSubtitle(track)
        } else {
            isChineseSubtitleSelected = false
        }
    }

    // MARK: - 进度上报与后台暂停（§6.4）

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
        let client = apiClient
        Task.detached(priority: .utility) {
            try? await client.reportPlaybackStart(report)
        }
    }

    private func startPeriodicProgressTimer() {
        progressTimerTask?.cancel()
        progressTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, let self, !self.isShuttingDown else { return }
                self.reportProgressIfAllowed(isEvent: false)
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
        setPaused(true)
    }

    // MARK: - Helpers

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }

    private func executeMpvCommand(_ args: [String]) {
        guard let mpv else { return }
        var cArgs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
        cArgs.append(nil)
        defer {
            for ptr in cArgs where ptr != nil {
                free(ptr)
            }
        }
        cArgs.withUnsafeMutableBufferPointer { buf in
            let constPtr = UnsafeMutableRawPointer(buf.baseAddress)?.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
            _ = mpv_command(mpv, constPtr)
        }
    }

    private func getMpvString(_ name: String) -> String? {
        guard let mpv, let ptr = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(ptr) }
        return String(cString: ptr)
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
