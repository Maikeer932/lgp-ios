import SwiftUI
import UIKit

/// T6 播放页（libmpv 横屏全屏直连核心；T7 将替换为完整液态玻璃控件与全部手势）。
struct PlayerCoreScreen: View {
    @StateObject private var controller: MpvPlayerController
    private let sessionStore: SessionStore
    var onToggleOrientation: ((_ toPortrait: Bool) -> Void)? = nil
    var onBack: (_ lastPositionSeconds: Double) -> Void

    @State private var showOverlay: Bool = true
    @State private var showDiagOverlay: Bool = false
    @State private var showTrackSheet: Bool = false
    @State private var draggingProgress: Double? = nil
    @State private var isPortraitMode: Bool = false
    @State private var storedRenderPreset: PlayerRenderPreset = PlayerRenderPreset.stored

    // R2：统一手势层状态（倍速标记、拖动/亮度/音量 HUD、双击提示、锁屏、退出恢复亮度）
    @State private var isScreenLocked: Bool = false
    @State private var showUnlockButton: Bool = false
    @State private var longPressSpeedBadge: String? = nil
    @State private var seekGesturePrimary: String? = nil
    @State private var seekGestureDelta: String? = nil
    @State private var levelHudText: String? = nil
    @State private var doubleTapToastText: String? = nil
    @State private var doubleTapToastTask: Task<Void, Never>? = nil
    @State private var aspectToastText: String? = nil
    @State private var aspectToastTask: Task<Void, Never>? = nil
    @State private var overlayAutoHideTask: Task<Void, Never>? = nil
    @State private var initialScreenBrightness: CGFloat? = nil

    init(
        apiClient: EmbyApiClient,
        sessionStore: SessionStore,
        itemId: String,
        title: String,
        resumeTicks: Int64 = 0,
        e2ePlaySeq: Int = 0,
        onToggleOrientation: ((_ toPortrait: Bool) -> Void)? = nil,
        onBack: @escaping (_ lastPositionSeconds: Double) -> Void
    ) {
        self.sessionStore = sessionStore
        self.onToggleOrientation = onToggleOrientation
        _controller = StateObject(
            wrappedValue: MpvPlayerController(
                apiClient: apiClient,
                sessionStore: sessionStore,
                itemId: itemId,
                title: title,
                resumeTicks: resumeTicks,
                e2ePlaySeq: e2ePlaySeq
            )
        )
        self.onBack = onBack
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            MpvVideoViewRepresentable(
                renderPreset: controller.activeRenderPreset,
                lockDrawableAfterFirstFrame: controller.playbackRestarted,
                onLayoutStats: { count, bounds, drawable, scale, nativeScale in
                    controller.updateLayoutStats(
                        count: count,
                        bounds: bounds,
                        drawable: drawable,
                        scale: scale,
                        nativeScale: nativeScale
                    )
                },
                onLayerReady: { layer in
                    controller.attachLayerAndStart(layer)
                }
            )
            .ignoresSafeArea()

            // R2：统一手势层（单击、双击左/中/右、长按倍速及左右拖切档、横向拖 seek、左亮度、右音量、锁屏屏蔽）
            PlayerGestureOverlay(
                isLocked: isScreenLocked,
                currentPositionProvider: { controller.positionSeconds },
                durationProvider: { controller.durationSeconds },
                longPressInitialSpeed: sessionStore.longPressSpeed,
                onSingleTap: {
                    withAnimation(LgMotion.fadeFast) {
                        showOverlay.toggle()
                    }
                    if showOverlay {
                        scheduleOverlayAutoHide()
                    } else {
                        overlayAutoHideTask?.cancel()
                    }
                },
                onToggleUnlockButton: {
                    withAnimation(LgMotion.fadeFast) {
                        showUnlockButton.toggle()
                    }
                },
                onDoubleTapLeft: {
                    let step = sessionStore.doubleTapSeekSeconds
                    controller.seekRelative(by: -Double(step))
                    showDoubleTapToast("« 后退 \(step) 秒")
                },
                onDoubleTapRight: {
                    let step = sessionStore.doubleTapSeekSeconds
                    controller.seekRelative(by: Double(step))
                    showDoubleTapToast("前进 \(step) 秒 »")
                },
                onDoubleTapCenter: {
                    controller.togglePlayPause()
                },
                onLongPressSpeedChange: { speed, badge in
                    if let speed {
                        controller.setPlaybackSpeed(speed)
                    }
                    longPressSpeedBadge = badge
                },
                onSeekPreview: { primary, delta in
                    seekGesturePrimary = primary
                    seekGestureDelta = delta
                },
                onCommitSeek: { target in
                    controller.seek(toSeconds: target)
                },
                onLevelHud: { text in
                    levelHudText = text
                },
                onThreeFingerTap: {
                    withAnimation(LgMotion.fadeFast) {
                        showDiagOverlay.toggle()
                    }
                }
            )
            .ignoresSafeArea()

            // R2：长按倍速顶部胶囊标记（居中）
            if let badge = longPressSpeedBadge {
                VStack {
                    HStack(spacing: 8) {
                        Text("▶▶")
                            .lgTextStyle(LgType.footnote)
                            .foregroundColor(LgColors.tint)
                        Text(badge)
                            .lgTextStyle(LgType.headline, tabularNums: true)
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.68))
                    .clipShape(Capsule())
                    .padding(.top, 24)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // R2：中央手势 HUD（横向拖动预览 / 亮度 / 音量 / 双击提示）
            if let centerPrimary = seekGesturePrimary ?? levelHudText ?? doubleTapToastText {
                VStack(spacing: 4) {
                    Text(centerPrimary)
                        .lgTextStyle(LgType.headline, tabularNums: true)
                        .foregroundColor(.white)
                    if let delta = seekGestureDelta {
                        Text(delta)
                            .lgTextStyle(LgType.subhead, tabularNums: true)
                            .foregroundColor(LgColors.tint)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(Color.black.opacity(0.68))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .allowsHitTesting(false)
            }

            // S5：画面比例切换中心淡出提示胶囊（1 秒自动淡出，照安卓 PlayerAspectToastPill）
            if let aspectLabel = aspectToastText {
                Text(aspectLabel)
                    .lgTextStyle(LgType.subhead.withWeight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.72))
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                    )
                    .padding(.bottom, 84)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }

            // R2：锁屏时单击显示的解锁按钮
            if isScreenLocked && showUnlockButton {
                HStack {
                    LgLiquidGlassIconButton(
                        systemName: "lock.fill",
                        size: 44,
                        iconSize: 18,
                        iconTint: .white,
                        darkScrim: true,
                        useMaterial: false
                    ) {
                        withAnimation(LgMotion.fadeFast) {
                            isScreenLocked = false
                            showUnlockButton = false
                            showOverlay = true
                        }
                    }
                    .accessibilityIdentifier("player_unlock_button")
                    .padding(.leading, 24)
                    Spacer()
                }
                .transition(.opacity)
            }

            if controller.isLoading || controller.isBuffering {
                VStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.2)
                    Text(Self.formatLiveSpeed(controller.cacheSpeedBytesPerSec))
                        .lgTextStyle(LgType.caption1.withWeight(.semibold), tabularNums: true)
                        .foregroundColor(Color.white.opacity(0.92))
                }
                .allowsHitTesting(false)
            }

            // 1:1 对齐安卓 PlayerActivity.kt:1904-1928：播放页右上角实时显示当前缓存下载速度（MB/s 或 KB/s）
            VStack {
                HStack {
                    Spacer()
                    Text(Self.formatLiveSpeed(controller.cacheSpeedBytesPerSec))
                        .lgTextStyle(LgType.caption1.withWeight(.semibold), tabularNums: true)
                        .foregroundColor(Color.white.opacity(0.92))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.44))
                        .clipShape(Capsule())
                        .accessibilityIdentifier("player_live_speed_badge")
                }
                .padding(.top, (showOverlay && !isScreenLocked) ? 66 : 18)
                .padding(.trailing, 16)
                Spacer()
            }
            .allowsHitTesting(false)

            if controller.errorMessage != nil {
                VStack(spacing: 14) {
                    Text("播放失败")
                        .lgTextStyle(LgType.subhead)
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                    LgPrimaryButton(title: "重试", fullWidth: false) {
                        controller.retry()
                    }
                }
                .padding(24)
            }

            if showOverlay && !isScreenLocked {
                VStack {
                    // 顶栏（独立玻璃容器，避免 iOS 26 GlassEffectContainer 覆盖全屏拦截中央手势）
                    LgGlassContainer(spacing: 12) {
                        HStack(spacing: 12) {
                        LgLiquidGlassIconButton(
                            systemName: "chevron.left",
                            size: 40,
                            iconSize: 18,
                            iconTint: .white,
                            darkScrim: true,
                            useMaterial: false
                        ) {
                            exitPlayer()
                        }
                        .accessibilityIdentifier("player_back_button")
                        Text(controller.title)
                            .lgTextStyle(LgType.headline)
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .onLongPressGesture(minimumDuration: 2.0) {
                                withAnimation(LgMotion.fadeFast) {
                                    showDiagOverlay.toggle()
                                }
                            }
                        Spacer()
                        LgLiquidGlassIconButton(
                            systemName: "lock.open",
                            size: 40,
                            iconSize: 17,
                            iconTint: .white,
                            darkScrim: true,
                            useMaterial: false
                        ) {
                            withAnimation(LgMotion.fadeFast) {
                                isScreenLocked = true
                                showOverlay = false
                                showUnlockButton = true
                            }
                        }
                        .accessibilityIdentifier("player_lock_button")
                        LgLiquidGlassIconButton(
                            systemName: "captions.bubble",
                            size: 40,
                            iconSize: 18,
                            iconTint: .white,
                            darkScrim: true,
                            useMaterial: false
                        ) {
                            showTrackSheet = true
                        }
                        .accessibilityIdentifier("player_tracks_button")
                        LgLiquidGlassIconButton(
                            systemName: "aspectratio",
                            size: 40,
                            iconSize: 18,
                            iconTint: .white,
                            darkScrim: true,
                            useMaterial: false
                        ) {
                            let next = controller.cycleAspectMode()
                            showAspectToast("画面比例：\(next.label)")
                            scheduleOverlayAutoHide()
                        }
                        .accessibilityIdentifier("player_aspect_button")
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)

                    Spacer(minLength: 0)

                    // 底栏：播放/暂停 + 进度条 + 时间（独立玻璃容器）
                    LgGlassContainer(spacing: 12) {
                        HStack(spacing: 12) {
                        LgLiquidGlassIconButton(
                            systemName: controller.isPaused ? "play.fill" : "pause.fill",
                            size: 40,
                            iconSize: 18,
                            iconTint: .white,
                            darkScrim: true,
                            useMaterial: false
                        ) {
                            controller.togglePlayPause()
                            scheduleOverlayAutoHide()
                        }

                        Text(TimeTicks.formatSeconds(Int64(draggingProgress ?? controller.positionSeconds)))
                            .lgTextStyle(LgType.caption1, tabularNums: true)
                            .foregroundColor(.white)

                        // P1：全宽可点可拖的高热区进度条（三段轨道：未缓冲 16% / 已缓冲 55% / 已播放 96%）
                        let displayPos = draggingProgress ?? controller.positionSeconds
                        let rawBuffered = max(controller.bufferEndSeconds, controller.positionSeconds + max(0, controller.bufferAheadSeconds))
                        let effectiveBuffered: Double = {
                            let dur = max(controller.durationSeconds, 1)
                            if let dragPos = draggingProgress {
                                // 手指拖离已缓存区间时，缓冲条跟随手指位置，不显示旧位置残留
                                if dragPos < controller.positionSeconds - 15.0 || dragPos > rawBuffered {
                                    return min(dur, max(0, dragPos))
                                }
                            }
                            return min(dur, max(rawBuffered, displayPos))
                        }()
                        PlayerSeekBar(
                            value: displayPos,
                            bufferedSeconds: effectiveBuffered,
                            duration: max(controller.durationSeconds, 1),
                            onChanged: { newVal in
                                draggingProgress = newVal
                                overlayAutoHideTask?.cancel()
                            },
                            onEnded: { target in
                                draggingProgress = nil
                                controller.seek(toSeconds: target)
                                scheduleOverlayAutoHide()
                            }
                        )
                        .accessibilityIdentifier("player_seek_slider")

                        Text(TimeTicks.formatSeconds(Int64(controller.durationSeconds)))
                            .lgTextStyle(LgType.caption1, tabularNums: true)
                            .foregroundColor(LgColors.label2)

                        if onToggleOrientation != nil {
                            LgLiquidGlassIconButton(
                                systemName: isPortraitMode ? "rectangle.landscape.rotate" : "rectangle.portrait.rotate",
                                size: 40,
                                iconSize: 18,
                                iconTint: .white,
                                darkScrim: true,
                                useMaterial: false
                            ) {
                                isPortraitMode.toggle()
                                onToggleOrientation?(isPortraitMode)
                                scheduleOverlayAutoHide()
                            }
                            .accessibilityIdentifier("player_orientation_button")
                        }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
                .transition(.opacity)
            }

            // S5：字幕切换弹层（第一项固定为「关闭字幕」，当前选中项打勾）
            LgBottomSheet(
                isPresented: $showTrackSheet,
                title: "字幕",
                fitContent: true,
                maxHeightRatio: 0.78
            ) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        LgGroupedSection {
                            let isSubOff = (controller.activeSubtitleId == "no" || controller.activeSubtitleId.isEmpty)
                            LgGroupedRow(
                                title: "关闭字幕",
                                leadingSystemImage: isSubOff ? "checkmark.circle.fill" : "nosign",
                                leadingIconTint: isSubOff ? LgColors.tint : nil,
                                titleColor: isSubOff ? LgColors.tint : nil,
                                trailing: isSubOff ? .value(text: "✓", color: LgColors.tint) : .none,
                                showDivider: !controller.subtitleTracks.isEmpty,
                                onClick: {
                                    controller.selectSubtitleTrack(id: nil)
                                    showTrackSheet = false
                                }
                            )
                            .accessibilityIdentifier("player_subtitle_off_button")
                            ForEach(Array(controller.subtitleTracks.enumerated()), id: \.element.id) { idx, track in
                                let isSelected = track.isSelected || controller.activeSubtitleId == String(track.id)
                                LgGroupedRow(
                                    title: track.displayLabel(),
                                    leadingSystemImage: isSelected ? "checkmark.circle.fill" : "captions.bubble",
                                    leadingIconTint: isSelected ? LgColors.tint : nil,
                                    titleColor: isSelected ? LgColors.tint : nil,
                                    trailing: isSelected ? .value(text: "✓", color: LgColors.tint) : .none,
                                    showDivider: idx < controller.subtitleTracks.count - 1,
                                    onClick: {
                                        controller.selectSubtitleTrack(id: track.id)
                                        showTrackSheet = false
                                    }
                                )
                            }
                        }
                        .padding(.horizontal, 16)
                        if controller.subtitleTracks.isEmpty {
                            Text("当前影片暂无可用字幕")
                                .lgTextStyle(LgType.footnote)
                                .foregroundColor(LgColors.label2)
                                .padding(.horizontal, 20)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }

            // 问题 D.2 + M1-P5：播放诊断浮层（三指单击或长按左上角标题 2 秒切换；不显示 URL 和 token）
            if showDiagOverlay {
                VStack {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text("播放诊断 · #\(controller.activeRenderPreset.rawValue)")
                                    .lgTextStyle(LgType.caption1.withWeight(.semibold))
                                    .foregroundColor(.white)
                                Button {
                                    storedRenderPreset = PlayerRenderPreset.cycleNext()
                                } label: {
                                    Text("渲染预设(#\(storedRenderPreset.rawValue))")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.white.opacity(0.92))
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                            Text("生效：\(controller.activeRenderPreset.label)")
                            if storedRenderPreset != controller.activeRenderPreset {
                                Text("下次生效：\(storedRenderPreset.label)")
                                    .foregroundColor(.yellow)
                            }
                            Text("解码：\(controller.hwdecCurrent) · interop=\(controller.diagHwdecInterop)")
                            Text("解码器：\(controller.diagVideoDecoder)")
                            Text("编码/分辨率：\(controller.videoCodec) · \(controller.videoWidth)×\(controller.videoHeight)")
                            Text("VP9硬解：\(controller.diagVp9HwSupported ? "是" : "否") · vp9_vt=\(controller.diagVp9VtHwaccel)")
                            Text("VO/GPU：\(controller.diagCurrentVo) / \(controller.diagGpuApi) · sync=\(controller.diagVideoSync)")
                            Text("帧率：vf=\(controller.diagEstVfFps) src=\(controller.diagContainerFps) · avsync=\(controller.diagAvsync)")
                            Text("掉帧：VO \(controller.frameDropCount) / 解码 \(controller.decoderFrameDropCount) / delayed \(controller.diagVoDelayedFrames)")
                            Text("布局：n=\(controller.diagLayoutCount) bounds=\(controller.diagBoundsText) drawable=\(controller.diagDrawableText) scale=\(controller.diagScaleText)")
                            Text(String(format: "swapchain 重建：%d · 内存：%.1f MB", controller.diagSwapchainRebuildCount, controller.diagMemoryMB))
                            Text(String(format: "缓冲领先：%.1f 秒 · 速度：%@", controller.bufferAheadSeconds, Self.formatSpeed(controller.cacheSpeedBytesPerSec)))
                            if controller.networkRetryCount > 0 || !controller.diagLastError.isEmpty {
                                Text("重试次数：\(controller.networkRetryCount)\(controller.diagLastError.isEmpty ? "" : " · \(controller.diagLastError)")")
                                    .foregroundColor(.orange)
                            }
                        }
                        .lgTextStyle(LgType.caption2, tabularNums: true)
                        .foregroundColor(Color.white.opacity(0.92))
                        .padding(10)
                        .background(Color.black.opacity(0.76))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                        }
                        Spacer()
                    }
                    .padding(.leading, 20)
                    .padding(.top, 60)
                    Spacer()
                }
                .transition(.opacity)
            }

            // 仅在 -e2e-reset 模式下挂载播放器状态探针（不输出片名）
            if CommandLine.arguments.contains("-e2e-reset") {
                let rawErr = controller.diagLastError.isEmpty ? (controller.errorMessage ?? "") : controller.diagLastError
                let errClean = rawErr
                    .replacingOccurrences(of: ";", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                let hwClean = controller.hwdecCurrent
                    .replacingOccurrences(of: ";", with: " ")
                let probe = String(
                    format: "state=%@;pos=%.2f;dur=%.2f;restart=%d;startup=%.2f;sid=%@;cnSub=%d;dlMB=%.2f;hwdec=%@;aspect=%@;err=%@",
                    controller.probeStateString,
                    controller.positionSeconds,
                    controller.durationSeconds,
                    controller.playbackRestarted ? 1 : 0,
                    controller.startupElapsedSeconds,
                    controller.activeSubtitleId,
                    controller.isChineseSubtitleSelected ? 1 : 0,
                    controller.downloadedMB,
                    hwClean,
                    controller.aspectMode.rawValue,
                    errClean
                )
                Text(probe)
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("lg_e2e_player_probe")
                    .accessibilityValue(probe)
                Text("pd")
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("lg_e2e_player_pdiag_probe")
                    .accessibilityValue(controller.e2eDiagDump)
            }
        }
        .statusBarHidden(true)
        .onAppear {
            if initialScreenBrightness == nil {
                initialScreenBrightness = UIScreen.main.brightness
            }
            scheduleOverlayAutoHide()
        }
        .onChange(of: showDiagOverlay) { visible in
            controller.isDiagOverlayVisible = visible
            if visible {
                controller.refreshDiagOverlayNow()
            }
        }
        .onDisappear {
            restoreInitialBrightnessIfNeeded()
            doubleTapToastTask?.cancel()
            aspectToastTask?.cancel()
            overlayAutoHideTask?.cancel()
            controller.shutdown()
        }
    }

    private func scheduleOverlayAutoHide() {
        overlayAutoHideTask?.cancel()
        overlayAutoHideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if showOverlay && !isScreenLocked && !showTrackSheet && draggingProgress == nil && !controller.isPaused {
                    withAnimation(LgMotion.fadeFast) {
                        showOverlay = false
                    }
                }
            }
        }
    }

    private func showAspectToast(_ text: String) {
        aspectToastTask?.cancel()
        withAnimation(LgMotion.fadeFast) {
            aspectToastText = text
        }
        aspectToastTask = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(LgMotion.fadeFast) {
                    aspectToastText = nil
                }
            }
        }
    }

    private func showDoubleTapToast(_ text: String) {
        doubleTapToastTask?.cancel()
        doubleTapToastText = text
        doubleTapToastTask = Task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                doubleTapToastText = nil
            }
        }
    }

    private func restoreInitialBrightnessIfNeeded() {
        if let saved = initialScreenBrightness {
            UIScreen.main.brightness = saved
            initialScreenBrightness = nil
        }
    }

    private func exitPlayer() {
        E2ETraceBuffer.markPlayerStage(seq: controller.e2ePlaySeq, stage: .backTap)
        let lastPos = controller.positionSeconds
        restoreInitialBrightnessIfNeeded()
        doubleTapToastTask?.cancel()
        aspectToastTask?.cancel()
        overlayAutoHideTask?.cancel()
        controller.shutdown()
        onBack(lastPos)
    }

    private static func formatLiveSpeed(_ bytesPerSec: Int64) -> String {
        if bytesPerSec <= 0 { return "0 KB/s" }
        let mb = Double(bytesPerSec) / (1024.0 * 1024.0)
        if mb >= 1.0 {
            return String(format: "%.1f MB/s", mb)
        }
        let kb = Double(bytesPerSec) / 1024.0
        return String(format: "%.0f KB/s", kb)
    }

    private static func formatSpeed(_ bytesPerSec: Int64) -> String {
        if bytesPerSec <= 0 { return "0 KB/s" }
        let mb = Double(bytesPerSec) / (1024.0 * 1024.0)
        if mb >= 1.0 {
            return String(format: "%.2f MB/s", mb)
        }
        let kb = Double(bytesPerSec) / 1024.0
        return String(format: "%.0f KB/s", kb)
    }
}

/// P1：高热区可点可拖播放器进度条（44pt 垂直热区，1:1 对齐安卓三段轨道：未缓冲 15% / 已缓冲 48% / 已播放 96%）。
private struct PlayerSeekBar: View {
    let value: Double
    let bufferedSeconds: Double
    let duration: Double
    var onChanged: (Double) -> Void
    var onEnded: (Double) -> Void

    @State private var isDragging: Bool = false

    private var fraction: CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(min(max(value / duration, 0), 1))
    }

    private var bufferedFraction: CGFloat {
        guard duration > 0 else { return 0 }
        let clampedBuf = min(max(bufferedSeconds, value), duration)
        return CGFloat(min(max(clampedBuf / duration, 0), 1))
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let thumbX = w * fraction
            let bufW = w * bufferedFraction
            let trackH: CGFloat = isDragging ? 10 : 6
            ZStack(alignment: .leading) {
                // 未缓冲底轨 白 16%
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.16))
                    .frame(height: trackH)

                // 已缓冲段 白 55%
                if bufW > 0 {
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.55))
                        .frame(width: bufW, height: trackH)
                }

                // 已播放段 白 96%
                if thumbX > 0 {
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.96))
                        .frame(width: thumbX, height: trackH)
                }
            }
            .animation(.easeOut(duration: 0.14), value: isDragging)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        isDragging = true
                        let pct = min(max(Double(g.location.x / w), 0), 1)
                        onChanged(pct * duration)
                    }
                    .onEnded { g in
                        isDragging = false
                        let pct = min(max(Double(g.location.x / w), 0), 1)
                        onEnded(pct * duration)
                    }
            )
        }
        .frame(height: 44)
    }
}
