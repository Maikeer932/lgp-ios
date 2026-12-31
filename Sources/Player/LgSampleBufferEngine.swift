import AVFoundation
import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Libswresample

/// 判定片源是否适合走 Apple 原生底层硬件直出内核（FFmpeg Libavformat 拆包 + AVSampleBufferDisplayLayer 零拷贝硬解直出）。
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

        // 若存在默认开启的内封复杂特效字幕（ASS/PGS），继续交由 MPVKit (libass) 渲染
        let defaultComplexSub = source.mediaStreams.contains { stream in
            guard stream.type.caseInsensitiveCompare("Subtitle") == .orderedSame,
                  !stream.isExternal,
                  stream.isDefault else { return false }
            let c = (stream.codec ?? "").lowercased()
            return complexSubtitleCodecs.contains(c) || c.contains("pgs") || c.contains("ass")
        }
        if defaultComplexSub { return false }

        return true
    }
}

/// 线程安全的中断标志，供 FFmpeg `AVIOInterruptCB` 毫秒级退出阻塞网络读。
private final class FFmpegAbortFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _aborted = false

    var isAborted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _aborted
    }

    func abort() {
        lock.lock()
        _aborted = true
        lock.unlock()
    }
}

private func lgFFmpegInterruptCallback(_ opaque: UnsafeMutableRawPointer?) -> Int32 {
    guard let opaque else { return 0 }
    let flag = Unmanaged<FFmpegAbortFlag>.fromOpaque(opaque).takeUnretainedValue()
    return flag.isAborted ? 1 : 0
}

/// Apple 原生底层直出播放内核：
/// - `Libavformat` 拆包（通吃 MKV / MP4 / MOV，100% 复用 LocalStreamProxy 预热与网速统计）
/// - `AVSampleBufferDisplayLayer` 直接接收压缩 H.264 / HEVC `CMSampleBuffer`（Apple 系统内核零拷贝 VideoToolbox 硬解直出，零 MoltenVK，无 AVPlayer I-frame 降级限制）
/// - `Libavcodec` + `Libswresample` 全音轨软解为 Float32 PCM 喂给 `AVSampleBufferAudioRenderer`（支持 AAC/AC3/EAC3/DTS/TrueHD/FLAC）
/// - `AVSampleBufferRenderSynchronizer` 统一硬件时钟同步，丝滑支持 0.5x–3.0x 无级变速
final class LgSampleBufferEngine: @unchecked Sendable {
    struct Metadata {
        let durationSec: Double
        let videoWidth: Int
        let videoHeight: Int
        let videoCodec: String
        let fps: Double
        let audioTracks: [TrackOption]
        let selectedAudioTrackId: Int?
    }

    struct Callbacks {
        var onMetadataReady: (@Sendable (Metadata) -> Void)?
        var onFirstFrame: (@Sendable () -> Void)?
        var onProgress: (@Sendable (_ positionSec: Double, _ bufferedEndSec: Double) -> Void)?
        var onBufferingChanged: (@Sendable (_ isBuffering: Bool) -> Void)?
        var onEnded: (@Sendable () -> Void)?
        var onFailure: (@Sendable (_ reason: String) -> Void)?
    }

    private weak var displayLayer: AVSampleBufferDisplayLayer?
    private let audioRenderer = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()

    private let demuxQueue = DispatchQueue(label: "com.liuguang.sbengine.demux", qos: .userInitiated)
    private let feedQueue = DispatchQueue(label: "com.liuguang.sbengine.feed", qos: .userInteractive)
    private let stateLock = NSLock()

    private let abortFlag = FFmpegAbortFlag()
    private var callbacks = Callbacks()

    // Playback state guarded by stateLock
    private var isStopped = false
    private var isPaused = false
    private var playbackRate: Float = 1.0
    private var seekRequestedSec: Double? = nil
    private var audioTrackSwitchStreamIdx: Int32? = nil
    private var startedClock = false
    private var firstFrameNotified = false
    private var durationSec: Double = 0
    private var lastQueuedVideoPtsSec: Double = 0
    private var isBufferingState = true

    // Bounded sample queues guarded by stateLock
    private var videoBufferQueue: [CMSampleBuffer] = []
    private var audioBufferQueue: [CMSampleBuffer] = []
    private let maxVideoQueueCount = 90
    private let maxAudioQueueCount = 90

    // Main-thread timer for UI progress sync
    private var progressTimer: DispatchSourceTimer?

    init(displayLayer: AVSampleBufferDisplayLayer, callbacks: Callbacks) {
        self.displayLayer = displayLayer
        self.callbacks = callbacks
        audioRenderer.audioTimePitchAlgorithm = .timeDomain
        synchronizer.addRenderer(displayLayer)
        synchronizer.addRenderer(audioRenderer)
        synchronizer.setRate(0.0, time: .zero)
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
                guard let self else { return }
                self.synchronizer.rate = rate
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
                guard let self else { return }
                self.synchronizer.rate = activeRate
            }
        }
    }

    func seek(toSeconds targetSec: Double) {
        let clamped = max(0, targetSec)
        stateLock.lock()
        seekRequestedSec = clamped
        videoBufferQueue.removeAll(keepingCapacity: true)
        audioBufferQueue.removeAll(keepingCapacity: true)
        stateLock.unlock()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.displayLayer?.flush()
            self.audioRenderer.flush()
            self.synchronizer.setRate(0.0, time: CMTime(seconds: clamped, preferredTimescale: 90_000))
        }
    }

    func selectAudioTrack(streamIndex: Int) {
        stateLock.lock()
        audioTrackSwitchStreamIdx = Int32(streamIndex)
        audioBufferQueue.removeAll(keepingCapacity: true)
        stateLock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.audioRenderer.flush()
        }
    }

    func stop() {
        stateLock.lock()
        if isStopped {
            stateLock.unlock()
            return
        }
        isStopped = true
        videoBufferQueue.removeAll()
        audioBufferQueue.removeAll()
        stateLock.unlock()

        abortFlag.abort()
        progressTimer?.cancel()
        progressTimer = nil

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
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

            // Auto-recover if iOS purged the hardware decoder while backgrounded
            if let layer = self.displayLayer, layer.status == .failed {
                layer.flush()
            }

            let cur = self.synchronizer.currentTime().seconds
            if cur.isFinite && cur >= 0 {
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
            guard let self else { return }
            while let dl = self.displayLayer, dl.isReadyForMoreMediaData {
                self.stateLock.lock()
                if self.isStopped || self.videoBufferQueue.isEmpty {
                    self.stateLock.unlock()
                    break
                }
                let sb = self.videoBufferQueue.removeFirst()
                let shouldNotifyFirst = !self.firstFrameNotified
                if shouldNotifyFirst { self.firstFrameNotified = true }
                self.stateLock.unlock()

                if dl.status == .failed {
                    dl.flush()
                }
                dl.enqueue(sb)
                if shouldNotifyFirst {
                    self.callbacks.onFirstFrame?()
                }
            }
        }

        audioRenderer.requestMediaDataWhenReady(on: feedQueue) { [weak self] in
            guard let self else { return }
            while self.audioRenderer.isReadyForMoreMediaData {
                self.stateLock.lock()
                if self.isStopped || self.audioBufferQueue.isEmpty {
                    self.stateLock.unlock()
                    break
                }
                let sb = self.audioBufferQueue.removeFirst()
                self.stateLock.unlock()

                if self.audioRenderer.status == .failed {
                    self.audioRenderer.flush()
                }
                self.audioRenderer.enqueue(sb)
            }
        }
    }

    private func kickRenderersIfNeeded() {
        feedQueue.async { [weak self] in
            guard let self else { return }
            while let dl = self.displayLayer, dl.isReadyForMoreMediaData {
                self.stateLock.lock()
                if self.isStopped || self.videoBufferQueue.isEmpty {
                    self.stateLock.unlock()
                    break
                }
                let sb = self.videoBufferQueue.removeFirst()
                let shouldNotifyFirst = !self.firstFrameNotified
                if shouldNotifyFirst { self.firstFrameNotified = true }
                self.stateLock.unlock()

                if dl.status == .failed { dl.flush() }
                dl.enqueue(sb)
                if shouldNotifyFirst {
                    self.callbacks.onFirstFrame?()
                }
            }

            while self.audioRenderer.isReadyForMoreMediaData {
                self.stateLock.lock()
                if self.isStopped || self.audioBufferQueue.isEmpty {
                    self.stateLock.unlock()
                    break
                }
                let sb = self.audioBufferQueue.removeFirst()
                self.stateLock.unlock()

                if self.audioRenderer.status == .failed { self.audioRenderer.flush() }
                self.audioRenderer.enqueue(sb)
            }
        }
    }

    // MARK: - Main FFmpeg Demux & Audio Decode Loop

    private func runDemuxLoop(url: String, initialStartSec: Double, authHeader: String?) {
        var fmtCtx: UnsafeMutablePointer<AVFormatContext>? = avformat_alloc_context()
        guard let ctx = fmtCtx else {
            callbacks.onFailure?("avformat_alloc_context failed")
            return
        }
        defer {
            if fmtCtx != nil {
                avformat_close_input(&fmtCtx)
            }
        }

        ctx.pointee.interrupt_callback.callback = lgFFmpegInterruptCallback
        ctx.pointee.interrupt_callback.opaque = Unmanaged.passUnretained(abortFlag).toOpaque()
        ctx.pointee.probesize = 2 * 1024 * 1024
        ctx.pointee.max_analyze_duration = 1_500_000

        var opts: OpaquePointer? = nil
        av_dict_set(&opts, "reconnect", "1", 0)
        av_dict_set(&opts, "reconnect_streamed", "1", 0)
        av_dict_set(&opts, "reconnect_delay_max", "5", 0)
        av_dict_set(&opts, "rw_timeout", "15000000", 0)
        if let authHeader, !authHeader.isEmpty {
            av_dict_set(&opts, "headers", "X-Emby-Authorization: \(authHeader)\r\n", 0)
        }
        defer {
            if opts != nil { av_dict_free(&opts) }
        }

        let openRet = avformat_open_input(&fmtCtx, url, nil, &opts)
        if openRet < 0 || abortFlag.isAborted {
            if !abortFlag.isAborted {
                callbacks.onFailure?("avformat_open_input failed (\(openRet))")
            }
            return
        }

        guard let openCtx = fmtCtx else { return }
        let findRet = avformat_find_stream_info(openCtx, nil)
        if findRet < 0 || abortFlag.isAborted {
            if !abortFlag.isAborted {
                callbacks.onFailure?("avformat_find_stream_info failed (\(findRet))")
            }
            return
        }

        let videoStreamIdx = av_find_best_stream(openCtx, AVMEDIA_TYPE_VIDEO, -1, -1, nil, 0)
        guard videoStreamIdx >= 0, let streams = openCtx.pointee.streams,
              let vStream = streams[Int(videoStreamIdx)],
              let vCodecPar = vStream.pointee.codecpar else {
            callbacks.onFailure?("no supported video stream")
            return
        }

        let vCodecId = vCodecPar.pointee.codec_id
        guard vCodecId == AV_CODEC_ID_H264 || vCodecId == AV_CODEC_ID_HEVC else {
            callbacks.onFailure?("unsupported video codec id \(vCodecId.rawValue)")
            return
        }

        guard let (videoFormatDesc, needsAnnexBToAvcc) = Self.buildVideoFormatDescription(codecpar: vCodecPar) else {
            callbacks.onFailure?("failed to build CMVideoFormatDescription")
            return
        }

        // Discover audio streams
        var activeAudioStreamIdx = av_find_best_stream(openCtx, AVMEDIA_TYPE_AUDIO, -1, videoStreamIdx, nil, 0)
        var audioTracks: [TrackOption] = []
        let nbStreams = Int(openCtx.pointee.nb_streams)
        for i in 0..<nbStreams {
            guard let st = streams[i], let cp = st.pointee.codecpar else { continue }
            if cp.pointee.codec_type == AVMEDIA_TYPE_AUDIO {
                let lang = Self.readDictString(st.pointee.metadata, key: "language")
                let title = Self.readDictString(st.pointee.metadata, key: "title")
                let codecName = avcodec_get_name(cp.pointee.codec_id).map { String(cString: $0) }
                let display = (title?.isEmpty == false ? title! : nil)
                    ?? ([lang?.uppercased(), codecName?.uppercased()].compactMap { $0 }.joined(separator: " · "))
                audioTracks.append(
                    TrackOption(
                        id: i,
                        title: display.isEmpty ? "音轨 #\(i)" : display,
                        language: lang,
                        isExternal: false,
                        isSelected: Int32(i) == activeAudioStreamIdx,
                        codec: codecName
                    )
                )
            }
        }

        let durSec = openCtx.pointee.duration > 0 ? Double(openCtx.pointee.duration) / Double(AV_TIME_BASE) : 0
        let avgFps = Self.q2d(vStream.pointee.avg_frame_rate)
        let rFps = Self.q2d(vStream.pointee.r_frame_rate)
        let fps = (avgFps.isFinite && avgFps > 1.0 && avgFps < 240.0) ? avgFps : ((rFps.isFinite && rFps > 1.0 && rFps < 240.0) ? rFps : 30.0)
        let vCodecName = (vCodecId == AV_CODEC_ID_HEVC) ? "HEVC" : "H.264"

        stateLock.lock()
        durationSec = durSec
        stateLock.unlock()

        callbacks.onMetadataReady?(
            Metadata(
                durationSec: durSec,
                videoWidth: Int(vCodecPar.pointee.width),
                videoHeight: Int(vCodecPar.pointee.height),
                videoCodec: vCodecName,
                fps: fps,
                audioTracks: audioTracks,
                selectedAudioTrackId: activeAudioStreamIdx >= 0 ? Int(activeAudioStreamIdx) : nil
            )
        )

        // Setup audio decoder + resampler (Float32 stereo 48kHz)
        var audioDecoder: AudioDecodePipe? = activeAudioStreamIdx >= 0
            ? AudioDecodePipe.create(stream: streams[Int(activeAudioStreamIdx)]!)
            : nil
        defer { audioDecoder?.close() }

        // Initial resume seek if requested
        var waitingForKeyframeAfterSeek = false
        if initialStartSec > 1.0 {
            let seekTarget = Int64(initialStartSec * Double(AV_TIME_BASE))
            if av_seek_frame(openCtx, -1, seekTarget, AVSEEK_FLAG_BACKWARD) >= 0 {
                waitingForKeyframeAfterSeek = true
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.startRendererPullLoops()
        }

        guard let pkt = av_packet_alloc() else {
            callbacks.onFailure?("av_packet_alloc failed")
            return
        }
        defer {
            var p: UnsafeMutablePointer<AVPacket>? = pkt
            av_packet_free(&p)
        }

        let vTimeBase = vStream.pointee.time_base
        var lastGoodVideoPtsSec = max(0, initialStartSec)

        while !abortFlag.isAborted {
            stateLock.lock()
            let stopped = isStopped
            let pendingSeek = seekRequestedSec
            if pendingSeek != nil { seekRequestedSec = nil }
            let pendingAudioSwitch = audioTrackSwitchStreamIdx
            if pendingAudioSwitch != nil { audioTrackSwitchStreamIdx = nil }
            let vCount = videoBufferQueue.count
            let aCount = audioBufferQueue.count
            stateLock.unlock()

            if stopped { break }

            if let newAudioIdx = pendingAudioSwitch,
               newAudioIdx >= 0,
               Int(newAudioIdx) < nbStreams,
               let newStream = streams[Int(newAudioIdx)] {
                audioDecoder?.close()
                audioDecoder = AudioDecodePipe.create(stream: newStream)
                activeAudioStreamIdx = newAudioIdx
            }

            if let targetSec = pendingSeek {
                let targetTs = Int64(targetSec * Double(AV_TIME_BASE))
                av_seek_frame(openCtx, -1, targetTs, AVSEEK_FLAG_BACKWARD)
                audioDecoder?.flush()
                waitingForKeyframeAfterSeek = true
                lastGoodVideoPtsSec = targetSec
                stateLock.lock()
                startedClock = false
                lastQueuedVideoPtsSec = targetSec
                stateLock.unlock()
                notifyBuffering(true)
            }

            // Backpressure when both queues are well-filled
            if vCount >= maxVideoQueueCount || (activeAudioStreamIdx >= 0 && aCount >= maxAudioQueueCount) {
                kickRenderersIfNeeded()
                Thread.sleep(forTimeInterval: 0.005)
                continue
            }

            av_packet_unref(pkt)
            let readRet = av_read_frame(openCtx, pkt)
            if readRet < 0 {
                if abortFlag.isAborted { break }
                // EOF
                if readRet == -541478725 /* AVERROR_EOF */ {
                    // Drain remaining queues briefly then notify ended
                    while !abortFlag.isAborted {
                        stateLock.lock()
                        let rem = videoBufferQueue.count + audioBufferQueue.count
                        let stoppedNow = isStopped
                        stateLock.unlock()
                        if stoppedNow || rem == 0 { break }
                        kickRenderersIfNeeded()
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                    callbacks.onEnded?()
                    break
                }
                Thread.sleep(forTimeInterval: 0.01)
                continue
            }

            if pkt.pointee.stream_index == videoStreamIdx {
                let isKey = (pkt.pointee.flags & AV_PKT_FLAG_KEY) != 0
                if waitingForKeyframeAfterSeek {
                    if !isKey { continue }
                    waitingForKeyframeAfterSeek = false
                }

                let rawPts = pkt.pointee.pts != Int64.min ? pkt.pointee.pts : pkt.pointee.dts
                let ptsSec = rawPts != Int64.min ? Double(rawPts) * Self.q2d(vTimeBase) : lastGoodVideoPtsSec
                lastGoodVideoPtsSec = max(0, ptsSec)
                let dtsSec = pkt.pointee.dts != Int64.min ? Double(pkt.pointee.dts) * Self.q2d(vTimeBase) : ptsSec
                let durPacketSec = pkt.pointee.duration > 0 ? Double(pkt.pointee.duration) * Self.q2d(vTimeBase) : (1.0 / fps)

                if let sb = Self.createVideoSampleBuffer(
                    packet: pkt,
                    formatDesc: videoFormatDesc,
                    ptsSec: ptsSec,
                    dtsSec: dtsSec,
                    durationSec: durPacketSec,
                    isKeyFrame: isKey,
                    convertAnnexB: needsAnnexBToAvcc
                ) {
                    var shouldStartClock = false
                    var rateToStart: Float = 1.0
                    stateLock.lock()
                    videoBufferQueue.append(sb)
                    if ptsSec > lastQueuedVideoPtsSec {
                        lastQueuedVideoPtsSec = ptsSec
                    }
                    if !startedClock && videoBufferQueue.count >= 4 {
                        startedClock = true
                        shouldStartClock = true
                        rateToStart = isPaused ? 0.0 : playbackRate
                    }
                    stateLock.unlock()

                    if shouldStartClock {
                        let startCMTime = CMTime(seconds: max(0, ptsSec), preferredTimescale: 90_000)
                        DispatchQueue.main.async { [weak self] in
                            guard let self else { return }
                            self.synchronizer.setRate(rateToStart, time: startCMTime)
                        }
                        notifyBuffering(false)
                    }
                    kickRenderersIfNeeded()
                }
            } else if pkt.pointee.stream_index == activeAudioStreamIdx, let aPipe = audioDecoder {
                if waitingForKeyframeAfterSeek { continue }
                let samples = aPipe.decode(packet: pkt)
                if !samples.isEmpty {
                    stateLock.lock()
                    audioBufferQueue.append(contentsOf: samples)
                    stateLock.unlock()
                    kickRenderersIfNeeded()
                }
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

    // MARK: - Video Format Description & SampleBuffer Construction

    private static func buildVideoFormatDescription(
        codecpar: UnsafeMutablePointer<AVCodecParameters>
    ) -> (CMVideoFormatDescription, Bool)? {
        guard let extra = codecpar.pointee.extradata, codecpar.pointee.extradata_size > 4 else {
            return nil
        }
        let extraSize = Int(codecpar.pointee.extradata_size)
        let codecId = codecpar.pointee.codec_id
        let isHevc = (codecId == AV_CODEC_ID_HEVC)

        // Check if extradata is Annex-B (starts with 0x00 0x00 0x01 or 0x00 0x00 0x00 0x01)
        let isAnnexB = (extra[0] == 0 && extra[1] == 0 && (extra[2] == 1 || (extra[2] == 0 && extra[3] == 1)))
        if isAnnexB {
            if let desc = buildFromAnnexBExtradata(extra: extra, size: extraSize, isHevc: isHevc) {
                return (desc, true)
            }
            return nil
        }

        // Standard AVCC / HVCC atom box from MP4 / MKV
        let atomKey = isHevc ? "hvcC" : "avcC"
        let atomData = Data(bytes: extra, count: extraSize) as CFData
        let atoms: [CFString: Any] = [atomKey as CFString: atomData]

        var extensions: [CFString: Any] = [
            kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms: atoms,
            kCMFormatDescriptionExtension_FullRangeVideo: (codecpar.pointee.color_range == AVCOL_RANGE_JPEG),
        ]

        // Preserve SDR / HDR10 / HLG color metadata
        switch codecpar.pointee.color_primaries {
        case AVCOL_PRI_BT2020:
            extensions[kCMFormatDescriptionExtension_ColorPrimaries] = kCMFormatDescriptionColorPrimaries_ITU_R_2020
        case AVCOL_PRI_BT709:
            extensions[kCMFormatDescriptionExtension_ColorPrimaries] = kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        default:
            break
        }
        switch codecpar.pointee.color_trc {
        case AVCOL_TRC_SMPTE2084:
            extensions[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ
        case AVCOL_TRC_ARIB_STD_B67:
            extensions[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG
        case AVCOL_TRC_BT709:
            extensions[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_ITU_R_709_2
        default:
            break
        }
        switch codecpar.pointee.color_space {
        case AVCOL_SPC_BT2020_NCL, AVCOL_SPC_BT2020_CL:
            extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_2020
        case AVCOL_SPC_BT709:
            extensions[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        default:
            break
        }

        var formatDesc: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: isHevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264,
            width: codecpar.pointee.width,
            height: codecpar.pointee.height,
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
                if nalType == 32 || nalType == 33 || nalType == 34 { // VPS, SPS, PPS
                    paramSets.append(nal)
                }
            } else {
                let nalType = nal[0] & 0x1F
                if nalType == 7 || nalType == 8 { // SPS, PPS
                    paramSets.append(nal)
                }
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
        packet: UnsafeMutablePointer<AVPacket>,
        formatDesc: CMVideoFormatDescription,
        ptsSec: Double,
        dtsSec: Double,
        durationSec: Double,
        isKeyFrame: Bool,
        convertAnnexB: Bool
    ) -> CMSampleBuffer? {
        guard let pktData = packet.pointee.data, packet.pointee.size > 0 else { return nil }
        let pktSize = Int(packet.pointee.size)

        let payloadData: Data
        if convertAnnexB {
            let nals = splitAnnexBNalUnits(ptr: pktData, size: pktSize)
            var avcc = Data(capacity: pktSize + 16)
            for nal in nals where !nal.isEmpty {
                var lenBE = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: &lenBE) { avcc.append(contentsOf: $0) }
                avcc.append(nal)
            }
            guard !avcc.isEmpty else { return nil }
            payloadData = avcc
        } else {
            payloadData = Data(bytes: pktData, count: pktSize)
        }

        let totalLen = payloadData.count
        var blockBuffer: CMBlockBuffer?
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

        let copyStatus = payloadData.withUnsafeBytes { rawBuf -> OSStatus in
            guard let base = rawBuf.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: bb,
                offsetIntoDestination: 0,
                dataLength: totalLen
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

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

    private static func q2d(_ r: AVRational) -> Double {
        r.den != 0 ? Double(r.num) / Double(r.den) : 0.0
    }

    private static func readDictString(_ dict: OpaquePointer?, key: String) -> String? {
        guard let dict, let entry = av_dict_get(dict, key, nil, 0), let val = entry.pointee.value else {
            return nil
        }
        return String(cString: val)
    }
}

// MARK: - FFmpeg Audio Decoder + SwrContext Resampler -> Float32 Stereo 48kHz PCM CMSampleBuffer

private final class AudioDecodePipe {
    private var codecCtx: UnsafeMutablePointer<AVCodecContext>?
    private var swrCtx: OpaquePointer?
    private var frame: UnsafeMutablePointer<AVFrame>?
    private let timeBase: AVRational
    private let outSampleRate: Int32 = 48_000
    private let outChannels: Int32 = 2
    private var audioFormatDesc: CMAudioFormatDescription?
    private var lastPtsSec: Double = 0

    private init(
        codecCtx: UnsafeMutablePointer<AVCodecContext>,
        swrCtx: OpaquePointer,
        frame: UnsafeMutablePointer<AVFrame>,
        timeBase: AVRational,
        audioFormatDesc: CMAudioFormatDescription
    ) {
        self.codecCtx = codecCtx
        self.swrCtx = swrCtx
        self.frame = frame
        self.timeBase = timeBase
        self.audioFormatDesc = audioFormatDesc
    }

    static func create(stream: UnsafeMutablePointer<AVStream>) -> AudioDecodePipe? {
        guard let codecpar = stream.pointee.codecpar,
              let codec = avcodec_find_decoder(codecpar.pointee.codec_id),
              let rawCtx = avcodec_alloc_context3(codec) else {
            return nil
        }
        var ctx: UnsafeMutablePointer<AVCodecContext>? = rawCtx
        if avcodec_parameters_to_context(rawCtx, codecpar) < 0 || avcodec_open2(rawCtx, codec, nil) < 0 {
            avcodec_free_context(&ctx)
            return nil
        }

        var outLayout = AVChannelLayout()
        av_channel_layout_default(&outLayout, 2)
        defer { av_channel_layout_uninit(&outLayout) }

        var inLayout = rawCtx.pointee.ch_layout
        var swr: OpaquePointer? = nil
        let swrRet = swr_alloc_set_opts2(
            &swr,
            &outLayout,
            AV_SAMPLE_FMT_FLT,
            48_000,
            &inLayout,
            rawCtx.pointee.sample_fmt,
            rawCtx.pointee.sample_rate > 0 ? rawCtx.pointee.sample_rate : 48_000,
            0,
            nil
        )
        guard swrRet >= 0, let validSwr = swr, swr_init(validSwr) >= 0 else {
            if swr != nil { swr_free(&swr) }
            avcodec_free_context(&ctx)
            return nil
        }

        guard let frame = av_frame_alloc() else {
            swr_free(&swr)
            avcodec_free_context(&ctx)
            return nil
        }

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
        let descStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &desc
        )
        guard descStatus == noErr, let validDesc = desc else {
            var f: UnsafeMutablePointer<AVFrame>? = frame
            av_frame_free(&f)
            swr_free(&swr)
            avcodec_free_context(&ctx)
            return nil
        }

        return AudioDecodePipe(
            codecCtx: rawCtx,
            swrCtx: validSwr,
            frame: frame,
            timeBase: stream.pointee.time_base,
            audioFormatDesc: validDesc
        )
    }

    func flush() {
        if let ctx = codecCtx {
            avcodec_flush_buffers(ctx)
        }
    }

    func decode(packet: UnsafeMutablePointer<AVPacket>) -> [CMSampleBuffer] {
        guard let ctx = codecCtx, let swr = swrCtx, let frm = frame, let desc = audioFormatDesc else {
            return []
        }
        guard avcodec_send_packet(ctx, packet) >= 0 else { return [] }

        var output: [CMSampleBuffer] = []
        while avcodec_receive_frame(ctx, frm) >= 0 {
            defer { av_frame_unref(frm) }
            let inSamples = frm.pointee.nb_samples
            guard inSamples > 0 else { continue }

            let inRate = max(Int64(ctx.pointee.sample_rate), 1)
            let delay = swr_get_delay(swr, inRate)
            let maxOutSamples = Int(av_rescale_rnd(delay + Int64(inSamples), Int64(outSampleRate), inRate, AV_ROUND_UP))
            guard maxOutSamples > 0 else { continue }

            let byteCapacity = maxOutSamples * Int(outChannels) * MemoryLayout<Float>.size
            let outPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: byteCapacity)
            defer { outPtr.deallocate() }

            var outData: UnsafeMutablePointer<UInt8>? = outPtr
            let planeCount = av_sample_fmt_is_planar(ctx.pointee.sample_fmt) != 0
                ? max(1, min(Int(ctx.pointee.ch_layout.nb_channels), 8))
                : 1
            let inBuf = UnsafeMutablePointer<UnsafePointer<UInt8>?>.allocate(capacity: 8)
            inBuf.initialize(repeating: nil, count: 8)
            defer {
                inBuf.deinitialize(count: 8)
                inBuf.deallocate()
            }
            if let ext = frm.pointee.extended_data {
                for i in 0..<planeCount {
                    inBuf[i] = UnsafePointer(ext[i])
                }
            }
            let convertedSamples = swr_convert(swr, &outData, Int32(maxOutSamples), inBuf, inSamples)
            guard convertedSamples > 0 else { continue }

            let ptsSec: Double
            if frm.pointee.best_effort_timestamp != Int64.min {
                let tbScale = timeBase.den != 0 ? Double(timeBase.num) / Double(timeBase.den) : 0.0
                ptsSec = Double(frm.pointee.best_effort_timestamp) * tbScale
            } else {
                ptsSec = lastPtsSec
            }
            lastPtsSec = ptsSec + Double(convertedSamples) / Double(outSampleRate)

            let byteSize = Int(convertedSamples) * Int(outChannels) * MemoryLayout<Float>.size
            if let sb = createPcmSampleBuffer(
                bytes: outPtr,
                byteSize: byteSize,
                sampleCount: Int(convertedSamples),
                ptsSec: ptsSec,
                formatDesc: desc
            ) {
                output.append(sb)
            }
        }
        return output
    }

    private func createPcmSampleBuffer(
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

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: outSampleRate),
            presentationTimeStamp: CMTime(seconds: max(0, ptsSec), preferredTimescale: outSampleRate),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: bb,
            formatDescription: formatDesc,
            sampleCount: sampleCount,
            presentationTimeStamp: timing.presentationTimeStamp,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        return status == noErr ? sampleBuffer : nil
    }

    func close() {
        if frame != nil { av_frame_free(&frame) }
        if swrCtx != nil { swr_free(&swrCtx) }
        if codecCtx != nil { avcodec_free_context(&codecCtx) }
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
