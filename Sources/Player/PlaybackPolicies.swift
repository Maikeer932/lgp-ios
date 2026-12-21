import Foundation

enum PlaybackStartupPolicy {
    static let upstreamTimeout: TimeInterval = 6.5
    static let upstreamTimeoutMs = Int(upstreamTimeout * 1000)
    // 预留一秒给本地中转传递响应和首字节回调，直连沿用原来的总诊断计时。
    static let proxyDeadlineNs = UInt64((upstreamTimeout + 1) * 1_000_000_000)
    static let diagnosticDeadlineNs: UInt64 = 15_000_000_000

    static func directStart(initial: Double, position: Double, started: Bool, seek: Double?) -> Double {
        // 用户主动拖回开头也应优先采用；初始位置已按续播或一起看规则计算过。
        if let seek { return max(0, seek) }
        return max(0, started ? position : initial)
    }
}

/// 续播起播位置策略：有续播进度时退 3 秒（不小于 0）；一起看进房直接跳到房间位置，不退。
enum ResumeOffsetPolicy {
    static let rewindSeconds: Double = 3.0

    static func effectiveStartSeconds(resumePositionTicks: Int64, isJoiningWatchRoom: Bool = false) -> Double {
        let rawSec = TimeTicks.ticksToSeconds(max(0, resumePositionTicks))
        guard rawSec > 0 else { return 0 }
        if isJoiningWatchRoom { return rawSec }
        return max(0, rawSec - rewindSeconds)
    }
}

/// 续播与拖拽预读策略：续播起播或拖拽瞬间 demuxer-readahead-secs=0，playback-restart 出帧后恢复 30s（最大缓存开启时恢复 300s）。
enum PlaybackReadaheadPolicy {
    static let normalReadaheadSecs = "30"
    static let maxCacheReadaheadSecs = "300"
    static let resumeInitialReadaheadSecs = "0"

    static func initialReadaheadSecs(startPositionSec: Double) -> String {
        startPositionSec > 0 ? resumeInitialReadaheadSecs : normalReadaheadSecs
    }

    static func steadyStateReadaheadSecs(maxCacheEnabled: Bool) -> String {
        maxCacheEnabled ? maxCacheReadaheadSecs : normalReadaheadSecs
    }
}

/// 上游 403 自动换新 PlaybackInfo 重试一次策略。
enum Http403RetryPolicy {
    static func shouldRetryAfterEndFileError(lastUpstreamStatusCode: Int?, alreadyRetried: Bool) -> Bool {
        lastUpstreamStatusCode == 403 && !alreadyRetried
    }
}

/// 进度上报节奏与 1 秒合并策略（周期 30 秒，5 分钟播放 <= 10 次 Progress）。
final class ProgressReportPolicy {
    static let periodicIntervalMs: Int64 = 30_000
    static let coalesceWindowMs: Int64 = 1_000

    private let periodicIntervalMs: Int64
    private let coalesceWindowMs: Int64
    private var lastReportedAtMs: Int64 = 0

    init(
        periodicIntervalMs: Int64 = ProgressReportPolicy.periodicIntervalMs,
        coalesceWindowMs: Int64 = ProgressReportPolicy.coalesceWindowMs
    ) {
        self.periodicIntervalMs = periodicIntervalMs
        self.coalesceWindowMs = coalesceWindowMs
    }

    func reset() {
        lastReportedAtMs = 0
    }

    func shouldReportPeriodic(nowMs: Int64) -> Bool {
        if lastReportedAtMs > 0 && (nowMs - lastReportedAtMs) < periodicIntervalMs {
            return false
        }
        lastReportedAtMs = nowMs
        return true
    }

    func shouldReportEvent(nowMs: Int64) -> Bool {
        if lastReportedAtMs > 0 && (nowMs - lastReportedAtMs) < coalesceWindowMs {
            return false
        }
        lastReportedAtMs = nowMs
        return true
    }
}

/// 60 秒内非拖动缓冲 >= 3 次检测（每部最多提示一次）。
final class StallDetector {
    private let windowMs: Int64
    private let thresholdCount: Int
    private var timestamps: [Int64] = []
    private var promptedForCurrentItem = false

    init(windowMs: Int64 = 60_000, thresholdCount: Int = 3) {
        self.windowMs = windowMs
        self.thresholdCount = thresholdCount
    }

    func resetForNewItem() {
        timestamps.removeAll()
        promptedForCurrentItem = false
    }

    func recordStall(nowMs: Int64, isOriginalQuality: Bool) -> Bool {
        guard isOriginalQuality, !promptedForCurrentItem else { return false }
        timestamps.append(nowMs)
        timestamps.removeAll { (nowMs - $0) > windowMs }
        if timestamps.count >= thresholdCount {
            promptedForCurrentItem = true
            return true
        }
        return false
    }
}

struct IntroRange: Equatable {
    let startSec: Double
    let endSec: Double
}

enum IntroSkipDetector {
    static func findIntroRange(chapters: [EmbyChapter]) -> IntroRange? {
        guard !chapters.isEmpty else { return nil }
        let sorted = chapters.sorted { $0.startPositionTicks < $1.startPositionTicks }
        guard let startIdx = sorted.firstIndex(where: { $0.markerType?.caseInsensitiveCompare("IntroStart") == .orderedSame }) else {
            return nil
        }
        let startSec = TimeTicks.ticksToSeconds(sorted[startIdx].startPositionTicks)
        let explicitEnd = sorted.dropFirst(startIdx + 1).first { $0.markerType?.caseInsensitiveCompare("IntroEnd") == .orderedSame }
        let nextChapter = (startIdx + 1 < sorted.count) ? sorted[startIdx + 1] : nil
        guard let endTicks = explicitEnd?.startPositionTicks ?? nextChapter?.startPositionTicks else {
            return nil
        }
        let endSec = TimeTicks.ticksToSeconds(endTicks)
        guard endSec > startSec + 1.0 else { return nil }
        return IntroRange(startSec: startSec, endSec: endSec)
    }

    static func shouldShowSkipButton(range: IntroRange?, positionSec: Double) -> Bool {
        guard let range else { return false }
        return positionSec >= range.startSec && positionSec < range.endSec - 0.5
    }
}

enum AutoNextEpisodePolicy {
    static let promptBeforeEndSec: Double = 10.0
    static let minDurationSec: Double = 30.0

    static func shouldShowCountdown(
        hasNextEpisode: Bool,
        cancelledByUser: Bool,
        positionSec: Double,
        durationSec: Double
    ) -> Bool {
        guard hasNextEpisode, !cancelledByUser, durationSec >= minDurationSec else { return false }
        let remaining = durationSec - positionSec
        return remaining >= 0.0 && remaining <= promptBeforeEndSec
    }

    static func remainingSeconds(positionSec: Double, durationSec: Double) -> Int {
        let rem = max(0.0, durationSec - positionSec)
        return min(max(Int(ceil(rem)), 0), 10)
    }

    static func shouldAutoAdvanceOnEof(hasNextEpisode: Bool, cancelledByUser: Bool) -> Bool {
        hasNextEpisode && !cancelledByUser
    }
}

/// 长按倍速新规则（§6.5）：档位 1.5 / 2.0 / 3.0，起始档等于设置值，左右拖 56pt 换一档。
enum LongPressSpeedPolicy {
    static let tiers: [Double] = [1.5, 2.0, 3.0]
    static let dragStepPt: CGFloat = 56.0

    static func baseTierIndex(preferredSpeed: Double) -> Int {
        var bestIdx = 1 // 默认 2.0x
        var bestDiff = Double.greatestFiniteMagnitude
        for (idx, tier) in tiers.enumerated() {
            let diff = abs(tier - preferredSpeed)
            if diff < bestDiff {
                bestDiff = diff
                bestIdx = idx
            }
        }
        return bestIdx
    }

    static func resolvedSpeed(
        preferredSpeed: Double,
        horizontalDragPt: CGFloat,
        maxSmoothSpeed: Double = 3.0
    ) -> Double {
        let baseIdx = baseTierIndex(preferredSpeed: preferredSpeed)
        let deltaSteps: Int
        if horizontalDragPt <= -dragStepPt {
            deltaSteps = -Int(floor(abs(horizontalDragPt) / dragStepPt))
        } else if horizontalDragPt >= dragStepPt {
            deltaSteps = Int(floor(horizontalDragPt / dragStepPt))
        } else {
            deltaSteps = 0
        }
        let targetIdx = min(max(baseIdx + deltaSteps, 0), tiers.count - 1)
        return min(tiers[targetIdx], maxSmoothSpeed)
    }
}

/// 只决定预读范围，绝不用于定位。可变码率下若真实 Range 不重合，照常回源。
enum ResumeWarmRange {
    static func plan(total: Int64?, ticks: Int64, duration: Int64) -> ClosedRange<Int64>? {
        guard let total, total > 0, ticks > 300_000_000, duration > ticks else { return nil }
        let start = ResumeOffsetPolicy.effectiveStartSeconds(resumePositionTicks: ticks)
        let fraction = start / TimeTicks.ticksToSeconds(duration)
        guard fraction > 0, fraction < 1, total < Int64.max / 2 else { return nil }
        let offset = Int64(Double(total) * fraction)
        let first = offset - 512 * 1024
        guard first > 4 * 1024 * 1024, offset < total else { return nil }
        return first...min(total - 1, first + 1024 * 1024 - 1)
    }
}
