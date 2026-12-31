import AVFoundation
import CoreMedia
import Foundation
import UIKit

/// 判定片源是否适合走 Apple 原生底层硬件直出内核（FFmpeg 拆包 + AVSampleBufferDisplayLayer 零拷贝硬解直出）。
/// 通吃 MP4 / MKV / MOV / TS 的 H.264 / HEVC（含 4K60 2x/3x、全音轨 AAC/AC3/EAC3/DTS/TrueHD/FLAC）。
enum LgSampleBufferEnginePolicy {
    private static let supportedVideoCodecs: Set<String> = [
        "h264", "avc", "avc1", "hevc", "h265", "hvc1", "hev1",
    ]
    private static let complexSubtitleCodecs: Set<String> = [
        "ass", "ssa", "pgs", "pgssub", "hdmv_pgs_subtitle", "dvdsub", "dvd_subtitle", "dvbsub",
    ]

    static func canUseSampleBufferEngine(
        source: MediaSource,
        isTranscoding: Bool,
        decodeMode: DecodeModeOption
    ) -> Bool {
        if decodeMode == .software { return false }
        if isTranscoding { return false }

        let videoStreams = source.mediaStreams.filter { $0.type.caseInsensitiveCompare("Video") == .orderedSame }
        if let primaryVideo = videoStreams.first(where: { $0.isDefault }) ?? videoStreams.first {
            let vCodec = (primaryVideo.codec ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !vCodec.isEmpty && !supportedVideoCodecs.contains(vCodec) {
                return false
            }
        }

        // 若存在默认开启的内封复杂特效字幕（ASS/PGS），或仅含图形字幕（PGS/DVDSub）且无文本字幕，交由 MPVKit 渲染
        let bitmapSubCodecs: Set<String> = ["pgs", "pgssub", "hdmv_pgs_subtitle", "dvdsub", "dvd_subtitle", "dvbsub"]
        let allSubs = source.mediaStreams.filter { $0.type.caseInsensitiveCompare("Subtitle") == .orderedSame }
        let hasTextSub = allSubs.contains { s in
            let c = (s.codec ?? "").lowercased()
            return s.isExternal || (!bitmapSubCodecs.contains(c) && !c.contains("pgs") && !c.contains("dvd_sub"))
        }
        let hasBitmapSub = allSubs.contains { s in
            let c = (s.codec ?? "").lowercased()
            return !s.isExternal && (bitmapSubCodecs.contains(c) || c.contains("pgs") || c.contains("dvd_sub"))
        }
        if hasBitmapSub && !hasTextSub { return false }

        let defaultComplexSub = allSubs.contains { stream in
            guard !stream.isExternal, stream.isDefault else { return false }
            let c = (stream.codec ?? "").lowercased()
            return complexSubtitleCodecs.contains(c) || c.contains("pgs") || c.contains("ass")
        }
        if defaultComplexSub { return false }

        return true
    }
}

/// Apple 原生底层直出播放内核（Swift 侧零 Libav* 模块依赖，底层由 LgFFmpegBridge.c 驱动）：
/// - `LgFFmpegBridge` 拆包与全音轨软解（通吃 MKV / MP4 / MOV，100% 复用 LocalStreamProxy 预热与网速统计）
/// - `AVSampleBufferDisplayLayer` 直接接收压缩 H.264 / HEVC `CMSampleBuffer`（零拷贝 VideoToolbox 硬解直出，零 MoltenVK，无 AVPlayer I-frame 限制）
/// - `AVSampleBufferAudioRenderer` + `AVSampleBufferRenderSynchronizer` 统一硬件时钟同步，丝滑支持 0.5x–3.0x 无级变速
final class LgSampleBufferEngine: @unchecked Sendable {
    struct Metadata {
        let durationSec: Double
        let videoWidth: Int
        let videoHeight: Int
        let videoCodec: String
        let fps: Double
        let audioTracks: [TrackOption]
        let selectedAudioTrackId: Int?
        let subtitleTracks: [TrackOption]
        let selectedSubtitleTrackId: Int?
    }

    struct Callbacks {
        var onMetadataReady: (@Sendable (Metadata) -> Void)?
        var onFirstFrame: (@Sendable () -> Void)?
        var onProgress: (@Sendable (_ positionSec: Double, _ bufferedEndSec: Double) -> Void)?
        var onEmbeddedSubtitleCue: (@Sendable (_ cue: SimpleSubtitleCue) -> Void)?
        var onSeekReset: (@Sendable () -> Void)?
        var onBufferingChanged: (@Sendable (_ isBuffering: Bool) -> Void)?
        var onAutoPaused: (@Sendable () -> Void)?
        var onEnded: (@Sendable () -> Void)?
        var onFailure: (@Sendable (_ reason: String) -> Void)?
    }

    private weak var displayLayer: AVSampleBufferDisplayLayer?
    private let audioRenderer = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()

    private let demuxQueue = DispatchQueue(label: "com.liuguang.sbengine.demux", qos: .utility)
    private let feedQueue = DispatchQueue(label: "com.liuguang.sbengine.feed", qos: .default)
    private let stateLock = NSLock()
    private let demuxWakeSemaphore = DispatchSemaphore(value: 0)
    private var demuxSleeping = false

    private var demuxerHandle: OpaquePointer? = nil
    private var callbacks = Callbacks()

    // Playback state guarded by stateLock
    private var isStopped = false
    private var isPaused = false
    private var playbackRate: Float = 1.0
    private var seekRequestedSec: Double? = nil
    private var audioTrackSwitchStreamIdx: Int32? = nil
    private var subtitleTrackSwitchStreamIdx: Int32? = nil
    private var subtitleTrackSwitchRequested = false
    private var startedClock = false
    private var hasCompletedInitialStart = false
    private var seekGeneration: UInt64 = 0
    private var firstFrameNotified = false
    private var lastQueuedVideoPtsSec: Double = 0
    private var currentPlaybackPosSec: Double = 0
    private var isBufferingState = true

    // O(1) head-cursor bounded sample queues guarded by stateLock (zero O(N) memmove, immediate ARC release)
    private struct QueuedVideoItem {
        let sb: CMSampleBuffer
        let bytes: Int
        let ptsSec: Double
        let isKeyFrame: Bool
    }
    private struct QueuedAudioItem {
        let sb: CMSampleBuffer
        let bytes: Int
        let ptsSec: Double
    }
    private var videoBufferQueue: [QueuedVideoItem?] = []
    private var videoQueueHead: Int = 0
    private var audioBufferQueue: [QueuedAudioItem?] = []
    private var audioQueueHead: Int = 0
    private var queuedBytes: Int = 0
    private var maxBufferBytes: Int
    private let maxBufferAheadSec: Double
    private var bufferFullPaused = false

    private var progressTimer: DispatchSourceTimer?
    private let audioFormatDesc: CMAudioFormatDescription?
    private var notificationObservers: [NSObjectProtocol] = []
    private var wasPlayingBeforeInterruption = false

    init(
        displayLayer: AVSampleBufferDisplayLayer,
        maxBufferBytes: Int = 48 * 1024 * 1024,
        maxBufferAheadSec: Double = 45.0,
        callbacks: Callbacks
    ) {
        self.displayLayer = displayLayer
        // 根据设备物理内存动态设定安全上限，兼顾大缓存与低内存压缩功耗，避免轻微发热
        let physGB = Double(ProcessInfo.processInfo.physicalMemory) / (1024.0 * 1024.0 * 1024.0)
        let safeCapMB: Int = physGB >= 5.5 ? 192 : (physGB >= 3.5 ? 128 : 96)
        self.maxBufferBytes = max(16 * 1024 * 1024, min(maxBufferBytes, safeCapMB * 1024 * 1024))
        self.maxBufferAheadSec = max(30.0, min(maxBufferAheadSec, 300.0))
        self.callbacks = callbacks
        self.audioFormatDesc = Self.makeFloat32Stereo48kFormatDesc()
        audioRenderer.audioTimePitchAlgorithm = .timeDomain
        synchronizer.addRenderer(displayLayer)
        synchronizer.addRenderer(audioRenderer)
        synchronizer.setRate(0.0, time: .zero)
        installSystemObservers()
    }

    // MARK: - O(1) Queue Helpers (must hold stateLock)

    private var videoQueueCountLocked: Int { videoBufferQueue.count - videoQueueHead }
    private var audioQueueCountLocked: Int { audioBufferQueue.count - audioQueueHead }

    private func popVideoLocked() -> QueuedVideoItem? {
        guard videoQueueHead < videoBufferQueue.count else { return nil }
        let item = videoBufferQueue[videoQueueHead]
        videoBufferQueue[videoQueueHead] = nil
        videoQueueHead += 1
        if videoQueueHead == videoBufferQueue.count {
            videoBufferQueue.removeAll(keepingCapacity: true)
            videoQueueHead = 0
        } else if videoQueueHead >= 256 && videoQueueHead * 2 >= videoBufferQueue.count {
            videoBufferQueue.removeFirst(videoQueueHead)
            videoQueueHead = 0
        }
        return item
    }

    private func popAudioLocked() -> QueuedAudioItem? {
        guard audioQueueHead < audioBufferQueue.count else { return nil }
        let item = audioBufferQueue[audioQueueHead]
        audioBufferQueue[audioQueueHead] = nil
        audioQueueHead += 1
        if audioQueueHead == audioBufferQueue.count {
            audioBufferQueue.removeAll(keepingCapacity: true)
            audioQueueHead = 0
        } else if audioQueueHead >= 256 && audioQueueHead * 2 >= audioBufferQueue.count {
            audioBufferQueue.removeFirst(audioQueueHead)
            audioQueueHead = 0
        }
        return item
    }

    private func wakeDemuxerLocked() {
        if demuxSleeping {
            demuxSleeping = false
            demuxWakeSemaphore.signal()
        }
    }

    private func installSystemObservers() {
        let nc = NotificationCenter.default

        // 1. 回前台检测硬件解码会话是否被系统回收，若需 flush 则在当前位置做一次极速关键帧对齐，防止黑屏
        notificationObservers.append(
            nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                self?.recoverDisplayLayerIfNeeded(forceSeekCheck: true)
            }
        )

        if let layer = displayLayer {
            notificationObservers.append(
                nc.addObserver(
                    forName: .AVSampleBufferDisplayLayerRequiresFlushToResumeDecodingDidChange,
                    object: layer,
                    queue: .main
                ) { [weak self] _ in
                    self?.recoverDisplayLayerIfNeeded(forceSeekCheck: false)
                }
            )
        }

        // 2. 来电 / 语音等音频中断：暂停并在中断结束后重新激活音频会话 + flush 音频队列恢复有声
        notificationObservers.append(
            nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                guard let self,
                      let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
                self.stateLock.lock()
                let stopped = self.isStopped
                let currentlyPaused = self.isPaused
                let desiredRate = self.playbackRate
                self.stateLock.unlock()
                if stopped { return }

                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = !currentlyPaused
                    self.synchronizer.rate = 0.0
                case .ended:
                    let optsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optsRaw).contains(.shouldResume)
                    try? AVAudioSession.sharedInstance().setActive(true)
                    self.audioRenderer.flush()
                    if self.wasPlayingBeforeInterruption && shouldResume {
                        self.wasPlayingBeforeInterruption = false
                        self.synchronizer.rate = desiredRate
                    }
                @unknown default:
                    break
                }
            }
        )

        // 3. 拔掉有线/蓝牙耳机自动暂停并同步 UI
        notificationObservers.append(
            nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                guard let self,
                      let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason),
                      reason == .oldDeviceUnavailable else { return }
                self.stateLock.lock()
                let shouldPause = !self.isStopped && !self.isPaused
                self.stateLock.unlock()
                if shouldPause {
                    self.setPaused(true)
                    self.callbacks.onAutoPaused?()
                }
            }
        )

        // 4. 收到系统内存告警时自动收敛缓冲上限到 32MiB，杜绝大缓存引发 Jetsam 闪退
        notificationObservers.append(
            nc.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.stateLock.lock()
                let cap = 32 * 1024 * 1024
                if self.maxBufferBytes > cap {
                    self.maxBufferBytes = cap
                }
                self.stateLock.unlock()
            }
        )
    }

    private func recoverDisplayLayerIfNeeded(forceSeekCheck: Bool) {
        stateLock.lock()
        let stopped = isStopped
        let hasClock = startedClock
        let curPos = currentPlaybackPosSec
        stateLock.unlock()
        guard !stopped, hasClock, let layer = displayLayer else { return }

        let needsRecover = (layer.status == .failed) || layer.requiresFlushToResumeDecoding
        if needsRecover || (forceSeekCheck && layer.error != nil) {
            layer.flush()
            seek(toSeconds: max(0, curPos))
        }
    }

    func start(url: String, startSec: Double, authHeader: String?) {
        startProgressTimer()
        demuxQueue.async { [weak self] in
            self?.runDemuxLoop(url: url, initialStartSec: startSec, authHeader: authHeader)
        }
    }

    func setPaused(_ paused: Bool) {
        stateLock.lock()
        isPaused = paused
        let rate = paused ? 0.0 : playbackRate
        let hasClock = startedClock
        stateLock.unlock()

        if hasClock {
            DispatchQueue.main.async { [weak self] in
                self?.synchronizer.rate = rate
            }
        }
    }

    func setRate(_ rate: Double) {
        let clamped = Float(min(max(rate, 0.5), 3.0))
        stateLock.lock()
        playbackRate = clamped
        let activeRate = isPaused ? 0.0 : clamped
        let hasClock = startedClock
        stateLock.unlock()

        if hasClock {
            DispatchQueue.main.async { [weak self] in
                self?.synchronizer.rate = activeRate
            }
        }
    }

    func seek(toSeconds targetSec: Double) {
        let clamped = max(0, targetSec)
        stateLock.lock()

        // 优先尝试热缓冲内瞬时 Seek（如双击快进 10s/20s 命中已缓存队列）：
        // 零网络重连、100% 保留后续缓存、50ms 内直出关键帧！
        if startedClock && videoQueueHead < videoBufferQueue.count && clamped <= lastQueuedVideoPtsSec - 0.3 {
            let curPos = currentPlaybackPosSec
            var bestKeyIdx: Int? = nil
            var bestKeyPts: Double = clamped
            var firstKeyAfterIdx: Int? = nil
            var firstKeyAfterPts: Double = clamped

            for i in videoQueueHead..<videoBufferQueue.count {
                guard let entry = videoBufferQueue[i] else { continue }
                if entry.isKeyFrame {
                    if entry.ptsSec <= clamped + 0.5 {
                        bestKeyIdx = i
                        bestKeyPts = entry.ptsSec
                    } else if firstKeyAfterIdx == nil && entry.ptsSec <= clamped + 4.5 {
                        firstKeyAfterIdx = i
                        firstKeyAfterPts = entry.ptsSec
                        break
                    } else {
                        break
                    }
                }
            }

            // 若目标在当前播放点之后，避免因大 GOP 选到当前位置之前的旧关键帧而原地不动
            let chosen: (idx: Int, pts: Double)? = {
                if let bIdx = bestKeyIdx {
                    if clamped > curPos + 1.0 && bestKeyPts <= curPos + 0.5, let aIdx = firstKeyAfterIdx {
                        return (aIdx, firstKeyAfterPts)
                    }
                    return (bIdx, bestKeyPts)
                }
                if let aIdx = firstKeyAfterIdx {
                    return (aIdx, firstKeyAfterPts)
                }
                return nil
            }()

            if let hit = chosen {
                // 仅弹出目标关键帧之前的旧包，后续几十/上百 MB 缓存完整保留
                while videoQueueHead < hit.idx {
                    if let old = videoBufferQueue[videoQueueHead] {
                        queuedBytes = max(0, queuedBytes - old.bytes)
                        videoBufferQueue[videoQueueHead] = nil
                    }
                    videoQueueHead += 1
                }
                if videoQueueHead >= 256 && videoQueueHead * 2 >= videoBufferQueue.count {
                    videoBufferQueue.removeFirst(videoQueueHead)
                    videoQueueHead = 0
                }
                while audioQueueHead < audioBufferQueue.count {
                    guard let aItem = audioBufferQueue[audioQueueHead] else {
                        audioQueueHead += 1
                        continue
                    }
                    if aItem.ptsSec < hit.pts - 0.04 {
                        queuedBytes = max(0, queuedBytes - aItem.bytes)
                        audioBufferQueue[audioQueueHead] = nil
                        audioQueueHead += 1
                    } else {
                        break
                    }
                }
                if audioQueueHead == audioBufferQueue.count {
                    audioBufferQueue.removeAll(keepingCapacity: true)
                    audioQueueHead = 0
                } else if audioQueueHead >= 256 && audioQueueHead * 2 >= audioBufferQueue.count {
                    audioBufferQueue.removeFirst(audioQueueHead)
                    audioQueueHead = 0
                }

                currentPlaybackPosSec = hit.pts
                let bufEndSnapshot = max(hit.pts, lastQueuedVideoPtsSec)
                let lowBytes = Int(Double(maxBufferBytes) * 0.50)
                let lowAhead = maxBufferAheadSec * 0.50
                if bufferFullPaused && queuedBytes <= lowBytes && (lastQueuedVideoPtsSec - currentPlaybackPosSec) <= lowAhead {
                    bufferFullPaused = false
                    wakeDemuxerLocked()
                }
                let myGen = seekGeneration
                let targetCMTime = CMTime(seconds: max(0, hit.pts), preferredTimescale: 90_000)
                stateLock.unlock()

                callbacks.onProgress?(hit.pts, bufEndSnapshot)

                // 严格按 Apple AVSampleBufferRenderSynchronizer 顺序：
                // 1) 主线程先停表并将时钟精准定格到 targetCMTime
                // 2) feedQueue 清空旧帧并立刻喂入新关键帧与音频帧
                // 3) 主线程恢复播放速率（若未暂停）
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.synchronizer.setRate(0.0, time: targetCMTime)
                    self.feedQueue.async { [weak self] in
                        guard let self else { return }
                        self.displayLayer?.flush()
                        self.audioRenderer.flush()
                        self.drainQueuesToRenderers()
                        DispatchQueue.main.async { [weak self] in
                            guard let self else { return }
                            self.stateLock.lock()
                            let stillValid = !self.isStopped && self.startedClock && self.seekGeneration == myGen
                            let desiredRate: Float = self.isPaused ? 0.0 : self.playbackRate
                            self.stateLock.unlock()
                            if stillValid {
                                self.synchronizer.rate = desiredRate
                            }
                        }
                    }
                }
                return
            }
        }

        // 缓冲未命中（如大幅拖动或双击后退）：递增 seekGeneration 隔离旧帧，并立即停表防止 progressTimer 竞态
        seekGeneration &+= 1
        startedClock = false
        seekRequestedSec = clamped
        videoBufferQueue.removeAll(keepingCapacity: true)
        videoQueueHead = 0
        audioBufferQueue.removeAll(keepingCapacity: true)
        audioQueueHead = 0
        queuedBytes = 0
        bufferFullPaused = false
        lastQueuedVideoPtsSec = clamped
        currentPlaybackPosSec = clamped
        wakeDemuxerLocked()
        stateLock.unlock()

        callbacks.onSeekReset?()

        // 先在主线程停表，再在 feedQueue 串行 flush，避免与 drainQueuesToRenderers 并发冲突
        let seekCMTime = CMTime(seconds: clamped, preferredTimescale: 90_000)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.synchronizer.setRate(0.0, time: seekCMTime)
            self.feedQueue.async { [weak self] in
                guard let self else { return }
                self.displayLayer?.flush()
                self.audioRenderer.flush()
            }
        }
    }

    func selectAudioTrack(streamIndex: Int) {
        stateLock.lock()
        audioTrackSwitchStreamIdx = Int32(streamIndex)
        for i in audioQueueHead..<audioBufferQueue.count {
            if let item = audioBufferQueue[i] {
                queuedBytes = max(0, queuedBytes - item.bytes)
            }
        }
        audioBufferQueue.removeAll(keepingCapacity: true)
        audioQueueHead = 0
        wakeDemuxerLocked()
        stateLock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.audioRenderer.flush()
        }
    }

    func selectSubtitleTrack(streamIndex: Int?) {
        stateLock.lock()
        subtitleTrackSwitchStreamIdx = streamIndex.map { Int32($0) } ?? -1
        subtitleTrackSwitchRequested = true
        wakeDemuxerLocked()
        stateLock.unlock()
    }

    func stop() {
        stateLock.lock()
        if isStopped {
            stateLock.unlock()
            return
        }
        isStopped = true
        let handle = demuxerHandle
        videoBufferQueue.removeAll()
        videoQueueHead = 0
        audioBufferQueue.removeAll()
        audioQueueHead = 0
        queuedBytes = 0
        wakeDemuxerLocked()
        stateLock.unlock()

        if let handle {
            lg_ff_abort(handle)
        }
        progressTimer?.cancel()
        progressTimer = nil

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for obs in self.notificationObservers {
                NotificationCenter.default.removeObserver(obs)
            }
            self.notificationObservers.removeAll()
            self.synchronizer.rate = 0.0
            self.displayLayer?.stopRequestingMediaData()
            self.audioRenderer.stopRequestingMediaData()
            self.displayLayer?.flushAndRemoveImage()
            self.audioRenderer.flush()
            if let layer = self.displayLayer {
                self.synchronizer.removeRenderer(layer, at: .invalid, completionHandler: nil)
            }
            self.synchronizer.removeRenderer(self.audioRenderer, at: .invalid, completionHandler: nil)
        }
    }

    // MARK: - Progress Timer

    private func startProgressTimer() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.main)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stopped = self.isStopped
            let hasClock = self.startedClock
            let bufEnd = self.lastQueuedVideoPtsSec
            let paused = self.isPaused
            let desiredRate = self.playbackRate
            self.stateLock.unlock()
            if stopped || !hasClock { return }

            if let layer = self.displayLayer, layer.status == .failed {
                layer.flush()
            }

            let cur = self.synchronizer.currentTime().seconds
            if cur.isFinite && cur >= 0 {
                self.stateLock.lock()
                self.currentPlaybackPosSec = cur
                self.stateLock.unlock()
                self.callbacks.onProgress?(cur, max(cur, bufEnd))
            }
            if !paused && self.synchronizer.rate == 0.0 && bufEnd > cur + 0.2 {
                self.synchronizer.rate = desiredRate
            }
        }
        progressTimer = timer
        timer.resume()
    }

    // MARK: - Renderer Pull Loops

    private func startRendererPullLoops() {
        guard let layer = displayLayer else { return }
        layer.requestMediaDataWhenReady(on: feedQueue) { [weak self] in
            self?.drainQueuesToRenderers()
        }
        audioRenderer.requestMediaDataWhenReady(on: feedQueue) { [weak self] in
            self?.drainQueuesToRenderers()
        }
    }

    private func kickRenderersIfNeeded() {
        feedQueue.async { [weak self] in
            self?.drainQueuesToRenderers()
        }
    }

    private func drainQueuesToRenderers() {
        while let dl = displayLayer, dl.isReadyForMoreMediaData {
            stateLock.lock()
            if isStopped {
                stateLock.unlock()
                break
            }
            guard let item = popVideoLocked() else {
                stateLock.unlock()
                break
            }
            queuedBytes = max(0, queuedBytes - item.bytes)
            let lowBytes = Int(Double(maxBufferBytes) * 0.50)
            let lowAhead = maxBufferAheadSec * 0.50
            if bufferFullPaused && queuedBytes <= lowBytes && (lastQueuedVideoPtsSec - currentPlaybackPosSec) <= lowAhead {
                bufferFullPaused = false
                wakeDemuxerLocked()
            }
            let sb = item.sb
            let shouldNotifyFirst = !firstFrameNotified
            if shouldNotifyFirst { firstFrameNotified = true }
            stateLock.unlock()

            if dl.status == .failed { dl.flush() }
            dl.enqueue(sb)
            if shouldNotifyFirst {
                callbacks.onFirstFrame?()
            }
        }

        while audioRenderer.isReadyForMoreMediaData {
            stateLock.lock()
            if isStopped {
                stateLock.unlock()
                break
            }
            guard let item = popAudioLocked() else {
                stateLock.unlock()
                break
            }
            queuedBytes = max(0, queuedBytes - item.bytes)
            let lowBytes = Int(Double(maxBufferBytes) * 0.50)
            let lowAhead = maxBufferAheadSec * 0.50
            if bufferFullPaused && queuedBytes <= lowBytes && (lastQueuedVideoPtsSec - currentPlaybackPosSec) <= lowAhead {
                bufferFullPaused = false
                wakeDemuxerLocked()
            }
            let sb = item.sb
            stateLock.unlock()

            if audioRenderer.status == .failed { audioRenderer.flush() }
            audioRenderer.enqueue(sb)
        }
    }

    // MARK: - Main Demux Loop

    private func runDemuxLoop(url: String, initialStartSec: Double, authHeader: String?) {
        var errBuf = [CChar](repeating: 0, count: 160)
        let opened: OpaquePointer? = url.withCString { uPtr in
            if let authHeader, !authHeader.isEmpty {
                return authHeader.withCString { aPtr in
                    lg_ff_open(uPtr, aPtr, initialStartSec, &errBuf, Int32(errBuf.count))
                }
            }
            return lg_ff_open(uPtr, nil, initialStartSec, &errBuf, Int32(errBuf.count))
        }

        guard let handle = opened else {
            stateLock.lock()
            let stopped = isStopped
            stateLock.unlock()
            if !stopped {
                let errMsg = String(cString: errBuf)
                callbacks.onFailure?(errMsg.isEmpty ? "lg_ff_open failed" : errMsg)
            }
            return
        }

        stateLock.lock()
        if isStopped {
            stateLock.unlock()
            lg_ff_close(handle)
            return
        }
        demuxerHandle = handle
        stateLock.unlock()

        defer {
            stateLock.lock()
            demuxerHandle = nil
            stateLock.unlock()
            lg_ff_close(handle)
        }

        var info = LgFFStreamInfo()
        guard lg_ff_get_info(handle, &info) == 0,
              let (videoFormatDesc, convertAnnexB) = Self.buildVideoFormatDescription(info: info) else {
            callbacks.onFailure?("failed to build CMVideoFormatDescription")
            return
        }

        var audioTracks: [TrackOption] = []
        var tBuf = [CChar](repeating: 0, count: 128)
        var lBuf = [CChar](repeating: 0, count: 32)
        var cBuf = [CChar](repeating: 0, count: 32)
        for i in 0..<info.audio_track_count {
            var sIdx: Int32 = -1
            var sel: Int32 = 0
            if lg_ff_get_audio_track(handle, i, &sIdx, &tBuf, 128, &lBuf, 32, &cBuf, 32, &sel) == 0 {
                let title = String(cString: tBuf)
                let lang = String(cString: lBuf)
                let codec = String(cString: cBuf)
                let display = !title.isEmpty
                    ? title
                    : ([lang.isEmpty ? nil : lang.uppercased(), codec.isEmpty ? nil : codec.uppercased()]
                        .compactMap { $0 }.joined(separator: " · "))
                audioTracks.append(
                    TrackOption(
                        id: Int(sIdx),
                        title: display.isEmpty ? "音轨 #\(sIdx)" : display,
                        language: lang.isEmpty ? nil : lang,
                        isExternal: false,
                        isSelected: sel != 0,
                        codec: codec.isEmpty ? nil : codec
                    )
                )
            }
        }

        var subtitleTracks: [TrackOption] = []
        for i in 0..<info.subtitle_track_count {
            var sIdx: Int32 = -1
            var sel: Int32 = 0
            if lg_ff_get_subtitle_track(handle, i, &sIdx, &tBuf, 128, &lBuf, 32, &cBuf, 32, &sel) == 0 {
                let title = String(cString: tBuf)
                let lang = String(cString: lBuf)
                let codec = String(cString: cBuf)
                let display = !title.isEmpty
                    ? title
                    : ([lang.isEmpty ? nil : lang.uppercased(), codec.isEmpty ? nil : codec.uppercased()]
                        .compactMap { $0 }.joined(separator: " · "))
                subtitleTracks.append(
                    TrackOption(
                        id: Int(sIdx),
                        title: display.isEmpty ? "内封字幕 #\(sIdx)" : display,
                        language: lang.isEmpty ? nil : lang,
                        isExternal: false,
                        isSelected: sel != 0,
                        codec: codec.isEmpty ? nil : codec
                    )
                )
            }
        }

        callbacks.onMetadataReady?(
            Metadata(
                durationSec: info.duration_sec,
                videoWidth: Int(info.width),
                videoHeight: Int(info.height),
                videoCodec: info.video_codec_kind == 2 ? "HEVC" : "H.264",
                fps: info.fps,
                audioTracks: audioTracks,
                selectedAudioTrackId: info.active_audio_stream_idx >= 0 ? Int(info.active_audio_stream_idx) : nil,
                subtitleTracks: subtitleTracks,
                selectedSubtitleTrackId: info.active_subtitle_stream_idx >= 0 ? Int(info.active_subtitle_stream_idx) : nil
            )
        )

        DispatchQueue.main.async { [weak self] in
            self?.startRendererPullLoops()
        }

        var outPkt = LgFFOutputPacket()
        var bgPaceCounter: Int = 0
        while true {
            stateLock.lock()
            let stopped = isStopped
            let pendingSeek = seekRequestedSec
            if pendingSeek != nil { seekRequestedSec = nil }
            let pendingAudio = audioTrackSwitchStreamIdx
            if pendingAudio != nil { audioTrackSwitchStreamIdx = nil }
            let pendingSub: Int32? = subtitleTrackSwitchRequested ? subtitleTrackSwitchStreamIdx : nil
            subtitleTrackSwitchRequested = false
            stateLock.unlock()

            if stopped { break }

            if let newAudioIdx = pendingAudio {
                _ = lg_ff_select_audio(handle, newAudioIdx)
            }
            if let newSubIdx = pendingSub {
                _ = lg_ff_select_subtitle(handle, newSubIdx)
            }

            if let targetSec = pendingSeek {
                notifyBuffering(true)
                _ = lg_ff_seek(handle, targetSec)
                stateLock.lock()
                if seekRequestedSec == nil {
                    startedClock = false
                    lastQueuedVideoPtsSec = targetSec
                    currentPlaybackPosSec = targetSec
                }
                stateLock.unlock()
            }

            var shouldSleep = false
            var isGentleBackgroundFill = false
            stateLock.lock()
            let curMaxBytes = maxBufferBytes
            let lowBytes = Int(Double(curMaxBytes) * 0.50)
            let lowAhead = maxBufferAheadSec * 0.50
            let readGen = seekGeneration
            if !isStopped && seekRequestedSec == nil && audioTrackSwitchStreamIdx == nil && !subtitleTrackSwitchRequested {
                let liveAhead = lastQueuedVideoPtsSec - currentPlaybackPosSec
                if liveAhead >= 15.0 {
                    isGentleBackgroundFill = true
                }
                if bufferFullPaused {
                    if queuedBytes > lowBytes || liveAhead > lowAhead {
                        demuxSleeping = true
                        shouldSleep = true
                    } else {
                        bufferFullPaused = false
                    }
                } else if queuedBytes >= curMaxBytes || liveAhead >= maxBufferAheadSec {
                    bufferFullPaused = true
                    demuxSleeping = true
                    shouldSleep = true
                }
            }
            stateLock.unlock()
            if shouldSleep {
                _ = demuxWakeSemaphore.wait(timeout: .now() + 1.0)
                stateLock.lock()
                demuxSleeping = false
                stateLock.unlock()
                continue
            }

            let ret = lg_ff_read_next(handle, &outPkt)
            if ret == 1 {
                let isKey = (outPkt.is_keyframe != 0)
                if let ptr = outPkt.data, outPkt.size > 0,
                   let sb = Self.createVideoSampleBuffer(
                       data: ptr,
                       size: Int(outPkt.size),
                       formatDesc: videoFormatDesc,
                       ptsSec: outPkt.pts_sec,
                       dtsSec: outPkt.dts_sec,
                       durationSec: outPkt.duration_sec,
                       isKeyFrame: isKey,
                       convertAnnexB: convertAnnexB
                   ) {
                    var shouldStartClock = false
                    var startPtsSec: Double = outPkt.pts_sec
                    let pktBytes = Int(outPkt.size)
                    stateLock.lock()
                    // 若读取期间发生了新的 Seek，直接丢弃旧位置包，防止污染新队列
                    if readGen != seekGeneration || isStopped {
                        stateLock.unlock()
                        continue
                    }
                    let wasEmpty = (videoQueueCountLocked == 0)
                    videoBufferQueue.append(QueuedVideoItem(sb: sb, bytes: pktBytes, ptsSec: outPkt.pts_sec, isKeyFrame: isKey))
                    queuedBytes += pktBytes
                    if outPkt.pts_sec > lastQueuedVideoPtsSec {
                        lastQueuedVideoPtsSec = outPkt.pts_sec
                    }
                    let hasAudioTrack = info.audio_track_count > 0
                    let needVideoFrames = hasCompletedInitialStart ? 4 : 10
                    let needAudioFrames = hasCompletedInitialStart ? 1 : 2
                    let audioReady = !hasAudioTrack || audioQueueCountLocked >= needAudioFrames || videoQueueCountLocked >= (needVideoFrames + 8)
                    if !startedClock && videoQueueCountLocked >= needVideoFrames && audioReady {
                        startedClock = true
                        hasCompletedInitialStart = true
                        shouldStartClock = true
                        // 取初始队列里最小的 PTS 启动时钟，避免 B 帧重排导致起播前几帧因迟到被丢弃
                        var minVideoPts: Double? = nil
                        for idx in videoQueueHead..<videoBufferQueue.count {
                            if let entry = videoBufferQueue[idx], entry.ptsSec.isFinite && entry.ptsSec >= 0 {
                                minVideoPts = minVideoPts.map { min($0, entry.ptsSec) } ?? entry.ptsSec
                            }
                        }
                        startPtsSec = minVideoPts ?? max(0, outPkt.pts_sec)
                    }
                    let clockRunningNow = startedClock
                    stateLock.unlock()

                    if shouldStartClock {
                        let startCMTime = CMTime(seconds: max(0, startPtsSec), preferredTimescale: 90_000)
                        // 严格先设时钟到 startCMTime，再喂入预缓冲帧，最后启动主时钟，彻底避免起播/Seek 后画面定格
                        DispatchQueue.main.async { [weak self] in
                            guard let self else { return }
                            self.synchronizer.setRate(0.0, time: startCMTime)
                            self.feedQueue.async { [weak self] in
                                guard let self else { return }
                                self.drainQueuesToRenderers()
                                DispatchQueue.main.async { [weak self] in
                                    guard let self else { return }
                                    self.stateLock.lock()
                                    let valid = !self.isStopped && self.startedClock && self.seekGeneration == readGen
                                    let liveRate: Float = self.isPaused ? 0.0 : self.playbackRate
                                    self.stateLock.unlock()
                                    if valid {
                                        self.synchronizer.rate = liveRate
                                    }
                                }
                            }
                        }
                        notifyBuffering(false)
                    } else if clockRunningNow && wasEmpty {
                        kickRenderersIfNeeded()
                    }
                    // 当已缓冲超过 15 秒进入后台大缓存填充期时，每 8 帧轻微让出 8ms，
                    // 平缓匀速拉满大缓存，避免长时间顶满 Wi-Fi 射频与 CPU 导致机身轻微发热
                    if isGentleBackgroundFill {
                        bgPaceCounter += 1
                        if bgPaceCounter >= 8 {
                            bgPaceCounter = 0
                            Thread.sleep(forTimeInterval: 0.008)
                        }
                    } else {
                        bgPaceCounter = 0
                    }
                }
            } else if ret == 2 {
                if let ptr = outPkt.data, outPkt.size > 0, outPkt.sample_count > 0, let aDesc = audioFormatDesc,
                   let sb = Self.createPcmSampleBuffer(
                       bytes: ptr,
                       byteSize: Int(outPkt.size),
                       sampleCount: Int(outPkt.sample_count),
                       ptsSec: outPkt.pts_sec,
                       formatDesc: aDesc
                   ) {
                    let pktBytes = Int(outPkt.size)
                    stateLock.lock()
                    if readGen != seekGeneration || isStopped {
                        stateLock.unlock()
                        continue
                    }
                    let wasAudioEmpty = (audioQueueCountLocked == 0)
                    audioBufferQueue.append(QueuedAudioItem(sb: sb, bytes: pktBytes, ptsSec: outPkt.pts_sec))
                    queuedBytes += pktBytes
                    let clockRunningNow = startedClock
                    stateLock.unlock()
                    if clockRunningNow && wasAudioEmpty {
                        kickRenderersIfNeeded()
                    }
                }
            } else if ret == 3 {
                if let ptr = outPkt.data, outPkt.size > 0 {
                    let rawData = Data(bytes: ptr, count: Int(outPkt.size))
                    if let text = String(data: rawData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !text.isEmpty {
                        let cue = SimpleSubtitleCue(
                            startSec: outPkt.pts_sec,
                            endSec: outPkt.pts_sec + max(0.5, outPkt.duration_sec),
                            text: text
                        )
                        callbacks.onEmbeddedSubtitleCue?(cue)
                    }
                }
            } else if ret == 0 {
                // EOF: drain queues then notify ended
                while true {
                    stateLock.lock()
                    let rem = videoQueueCountLocked + audioQueueCountLocked
                    let s = isStopped
                    stateLock.unlock()
                    if s || rem == 0 { break }
                    kickRenderersIfNeeded()
                    Thread.sleep(forTimeInterval: 0.05)
                }
                callbacks.onEnded?()
                break
            } else if ret == -2 {
                Thread.sleep(forTimeInterval: 0.01)
            } else {
                break
            }
        }
    }

    private func notifyBuffering(_ buffering: Bool) {
        stateLock.lock()
        let changed = (isBufferingState != buffering)
        isBufferingState = buffering
        stateLock.unlock()
        if changed {
            callbacks.onBufferingChanged?(buffering)
        }
    }

    // MARK: - CoreMedia Format & SampleBuffer Builders

    private static func makeFloat32Stereo48kFormatDesc() -> CMAudioFormatDescription? {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var desc: CMAudioFormatDescription?
        let st = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &desc
        )
        return st == noErr ? desc : nil
    }

    private static func buildVideoFormatDescription(info: LgFFStreamInfo) -> (CMVideoFormatDescription, Bool)? {
        guard let extra = info.extradata, info.extradata_size > 4 else { return nil }
        let extraSize = Int(info.extradata_size)
        let isHevc = (info.video_codec_kind == 2)

        let isAnnexB = (extra[0] == 0 && extra[1] == 0 && (extra[2] == 1 || (extra[2] == 0 && extra[3] == 1)))
        if isAnnexB {
            if let desc = buildFromAnnexBExtradata(extra: extra, size: extraSize, isHevc: isHevc) {
                return (desc, true)
            }
            return nil
        }

        let atomKey = isHevc ? "hvcC" : "avcC"
        let atomData = Data(bytes: extra, count: extraSize) as CFData
        let atoms: [CFString: Any] = [atomKey as CFString: atomData]

        var extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: atoms,
            kCMFormatDescriptionExtension_FullRangeVideo: (info.full_range != 0),
        ]
        // BT.2020 = 9, BT.709 = 1; PQ = 16, HLG = 18
        if info.color_primaries == 9 {
            extensions[kCMFormatDescriptionExtension_ColorPrimaries] = kCMFormatDescriptionColorPrimaries_ITU_R_2020
        } else if info.color_primaries == 1 {
            extensions[kCMFormatDescriptionExtension_ColorPrimaries] = kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        }
        if info.color_trc == 16 {
            extensions[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
        } else if info.color_trc == 18 {
            extensions[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
        } else if info.color_trc == 1 {
            extensions[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_ITU_R_709_2
        }
        if info.color_space == 9 || info.color_space == 10 {
            extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
        } else if info.color_space == 1 {
            extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        }

        var formatDesc: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: isHevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
            width: info.width,
            height: info.height,
            extensions: extensions as CFDictionary,
            formatDescriptionOut: &formatDesc
        )
        guard status == noErr, let desc = formatDesc else { return nil }
        return (desc, false)
    }

    private static func buildFromAnnexBExtradata(
        extra: UnsafePointer<UInt8>,
        size: Int,
        isHevc: Bool
    ) -> CMVideoFormatDescription? {
        let nalUnits = splitAnnexBNalUnits(ptr: extra, size: size)
        var paramSets: [Data] = []
        for nal in nalUnits where !nal.isEmpty {
            if isHevc {
                let nalType = (nal[0] >> 1) & 0x3F
                if nalType == 32 || nalType == 33 || nalType == 34 { paramSets.append(nal) }
            } else {
                let nalType = nal[0] & 0x1F
                if nalType == 7 || nalType == 8 { paramSets.append(nal) }
            }
        }
        guard !paramSets.isEmpty else { return nil }

        var pointers: [UnsafePointer<UInt8>] = []
        var sizes: [Int] = []
        let keptBuffers = paramSets.map { data -> UnsafeMutablePointer<UInt8> in
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: data.count)
            data.copyBytes(to: buf, count: data.count)
            pointers.append(UnsafePointer(buf))
            sizes.append(data.count)
            return buf
        }
        defer { keptBuffers.forEach { $0.deallocate() } }

        var desc: CMVideoFormatDescription?
        let status: OSStatus = pointers.withUnsafeBufferPointer { ptrBuf in
            sizes.withUnsafeBufferPointer { sizeBuf in
                if isHevc {
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: paramSets.count,
                        parameterSetPointers: ptrBuf.baseAddress!,
                        parameterSetSizes: sizeBuf.baseAddress!,
                        nalUnitHeaderLength: 4,
                        extensions: nil,
                        formatDescriptionOut: &desc
                    )
                } else {
                    return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: paramSets.count,
                        parameterSetPointers: ptrBuf.baseAddress!,
                        parameterSetSizes: sizeBuf.baseAddress!,
                        nalUnitHeaderLength: 4,
                        formatDescriptionOut: &desc
                    )
                }
            }
        }
        return status == noErr ? desc : nil
    }

    private static func splitAnnexBNalUnits(ptr: UnsafePointer<UInt8>, size: Int) -> [Data] {
        var units: [Data] = []
        var i = 0
        var nalStart = -1
        while i < size {
            var scLen = 0
            if i + 3 < size && ptr[i] == 0 && ptr[i + 1] == 0 && ptr[i + 2] == 0 && ptr[i + 3] == 1 {
                scLen = 4
            } else if i + 2 < size && ptr[i] == 0 && ptr[i + 1] == 0 && ptr[i + 2] == 1 {
                scLen = 3
            }
            if scLen > 0 {
                if nalStart >= 0 && i > nalStart {
                    units.append(Data(bytes: ptr.advanced(by: nalStart), count: i - nalStart))
                }
                i += scLen
                nalStart = i
            } else {
                i += 1
            }
        }
        if nalStart >= 0 && size > nalStart {
            units.append(Data(bytes: ptr.advanced(by: nalStart), count: size - nalStart))
        }
        return units
    }

    private static func createVideoSampleBuffer(
        data: UnsafePointer<UInt8>,
        size: Int,
        formatDesc: CMVideoFormatDescription,
        ptsSec: Double,
        dtsSec: Double,
        durationSec: Double,
        isKeyFrame: Bool,
        convertAnnexB: Bool
    ) -> CMSampleBuffer? {
        // 零中间 Swift Data 拷贝：MP4/MKV 标准 AVCC/HVCC 包直接单次拷入 CMBlockBuffer，大幅降低 4K 功耗与发热
        let totalLen: Int
        var blockBuffer: CMBlockBuffer?
        if convertAnnexB {
            let nals = splitAnnexBNalUnits(ptr: data, size: size)
            var avcc = Data(capacity: size + 16)
            for nal in nals where !nal.isEmpty {
                var lenBE = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: &lenBE) { avcc.append(contentsOf: $0) }
                avcc.append(nal)
            }
            guard !avcc.isEmpty else { return nil }
            totalLen = avcc.count
            let bbStatus = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: totalLen,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: totalLen,
                flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &blockBuffer
            )
            guard bbStatus == kCMBlockBufferNoErr, let bb = blockBuffer else { return nil }
            let copyStatus = avcc.withUnsafeBytes { rawBuf -> OSStatus in
                guard let base = rawBuf.baseAddress else { return -1 }
                return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: bb, offsetIntoDestination: 0, dataLength: totalLen)
            }
            guard copyStatus == kCMBlockBufferNoErr else { return nil }
        } else {
            totalLen = size
            let bbStatus = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: totalLen,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: 0,
                dataLength: totalLen,
                flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &blockBuffer
            )
            guard bbStatus == kCMBlockBufferNoErr, let bb = blockBuffer else { return nil }
            guard CMBlockBufferReplaceDataBytes(
                with: data,
                blockBuffer: bb,
                offsetIntoDestination: 0,
                dataLength: totalLen
            ) == kCMBlockBufferNoErr else { return nil }
        }
        guard let bb = blockBuffer else { return nil }

        var timing = CMSampleTimingInfo(
            duration: durationSec > 0 ? CMTime(seconds: durationSec, preferredTimescale: 90_000) : .invalid,
            presentationTimeStamp: CMTime(seconds: max(0, ptsSec), preferredTimescale: 90_000),
            decodeTimeStamp: CMTime(seconds: max(0, dtsSec), preferredTimescale: 90_000)
        )
        var sampleSize = totalLen
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: bb,
            formatDescription: formatDesc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sb = sampleBuffer else { return nil }

        if !isKeyFrame,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sb
    }

    private static func createPcmSampleBuffer(
        bytes: UnsafePointer<UInt8>,
        byteSize: Int,
        sampleCount: Int,
        ptsSec: Double,
        formatDesc: CMAudioFormatDescription
    ) -> CMSampleBuffer? {
        var blockBuffer: CMBlockBuffer?
        let bbStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteSize,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteSize,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &blockBuffer
        )
        guard bbStatus == kCMBlockBufferNoErr, let bb = blockBuffer else { return nil }
        guard CMBlockBufferReplaceDataBytes(
            with: bytes,
            blockBuffer: bb,
            offsetIntoDestination: 0,
            dataLength: byteSize
        ) == kCMBlockBufferNoErr else { return nil }

        var sampleBuffer: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: bb,
            formatDescription: formatDesc,
            sampleCount: sampleCount,
            presentationTimeStamp: CMTime(seconds: max(0, ptsSec), preferredTimescale: 48_000),
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        return status == noErr ? sampleBuffer : nil
    }
}

extension VideoAspectMode {
    var sbVideoGravity: AVLayerVideoGravity {
        switch self {
        case .fill:
            return .resizeAspectFill
        case .stretch:
            return .resize
        default:
            return .resizeAspect
        }
    }
}
