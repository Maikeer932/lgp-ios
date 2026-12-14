import Foundation

/// M1 验收门槛（锁死，不准在后续提交中擅自修改）。
/// 数值严格对照「iOS 能用版 M1：工作规矩 + 分步任务单」第三部分验收表。
enum E2EThresholds {
    // MARK: - RESULT
    /// Claude 12-14 M2-B 授权：原值 8 + 1（/lgroom/me）+ 3（画廊轮播目标库：剧情/LTX）= 12
    static let coldRequestMax: Int = 12
    static let backCategoryDeltaExpected: Int = 0
    static let backHomeDeltaExpected: Int = 0
    static let latestMaxPerParentMax: Int = 1
    static let maxRequestsPerMinuteMax: Int = 5
    static let play5mDeltaMax: Int = 18

    // MARK: - PLAY（自动跑的 3 部：93715 -> 91616 -> 93715，每部同一标准，不分片子）
    static let autoPlayStartupMaxSec: Double = 10.0
    /// Claude 12-14 授权：93715 头部 moov 约 10MB，模拟器网速下首次冷起播（seq1）需先读完 moov，仅对 93715 seq1 放宽到 12 秒；其他片子与其他次序仍严格 ≤10 秒。
    static let coldMoov93715FirstStartupMaxSec: Double = 12.0
    /// T9 完成后恢复严格 ≤10 秒起播判定。
    static let enforceStartupTimeMax: Bool = true
    static let autoPlayObserveSec: TimeInterval = 10.0
    static let autoPlayMinAdvanceSec: Double = 5.0
    static let activeMpvAfterExitExpected: Int = 0

    // MARK: - PLAY（模拟器无 GPU 软解上限片子，仅豁免 advanced 判定，其余照常）
    // 依据：39e87f4 PTRACE: 1920x1080 HEVC 59.94fps, hwdec=no, voDrop 53→79, Simulator 无 GPU
    static let simSpecLimitedItemIds: Set<String> = ["91616"]

    // MARK: - PLAY（手动全套另加的高码率 3 部：94795、93094、92251）
    static let manualHighBitrateItemIds: Set<String> = ["94795", "93094", "92251"]
    static let manualHighBitrateStartupMaxSec: Double = 15.0

    // MARK: - 连播
    static let nextRequestWindowSec: TimeInterval = 1.5

    // MARK: - SEEK
    static let seekMaxMs: Int = 5000
    static let seekMinAdvanceAfterSec: Double = 3.0

    // MARK: - NAV
    static let detailOpenMaxMs: Int = 3000
    static let playerOpenMaxMs: Int = 3000
    static let playerCloseMaxMs: Int = 2000

    // MARK: - LAYOUT
    static let layoutWidthTolerancePt: Int = 0
    static let barBottomGapMinPt: Int = 0
    static let barBottomGapMaxPt: Int = 60

    // MARK: - BACKDROP
    static let backdropPullDownMaxDeltaPt: Double = 2.0
    static let backdropScrollUpMinDeltaPt: Double = 10.0

    // MARK: - 内存（M1-P9，Claude 授权：连播 3 部后第 3 部退出比第 1 部退出增长不超过 50MB）
    static let memGrowthMaxMB: Double = 50.0
}
