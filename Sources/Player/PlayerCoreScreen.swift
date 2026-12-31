import SwiftUI
import UIKit

/// T6 播放页（libmpv 横屏全屏直连核心；T7 将替换为完整液态玻璃控件与全部手势）。
struct PlayerCoreScreen: View {
    @AppStorage("lg_show_playback_speed") private var showPlaybackSpeed = true
    @StateObject private var controller: MpvPlayerController
    @StateObject private var watchRoomClient: WatchRoomClient
    @StateObject private var pipController = MpvPipController()
    private let sessionStore: SessionStore
    private let initialItemId: String
    private let initialResumeTicks: Int64
    private let createWatchRoom: Bool
    private let joinWatchRoomCode: String?
    private let initialPaused: Bool
    private let initialSpeed: Double
    var onToggleOrientation: ((_ toPortrait: Bool) -> Void)? = nil
    var onBack: (_ lastPositionSeconds: Double) -> Void

    @State private var showOverlay: Bool = true
    @State private var showDiagOverlay: Bool = false
    @State private var showTrackSheet: Bool = false
    @State private var showSpeedSheet: Bool = false
    @State private var draggingProgress: Double? = nil
    @State private var isPortraitMode: Bool = false
    @State private var storedRenderPreset: PlayerRenderPreset = PlayerRenderPreset.stored
    @State private var fixedBaseSpeed: Double
    @State private var lastFullscreenAspect: Double = 0.0

    // 一起看状态
    @State private var watchPartyActive: Bool
    @State private var chatExpanded: Bool = false
    @State private var hasUnreadChat: Bool = false
    @State private var chatMessages: [ChatDisplayMessage] = []
    @State private var floatingBubbles: [ChatDisplayMessage] = []
    @State private var showMembersSheet: Bool = false
    @State private var showHostLeaveConfirm: Bool = false
    @State private var currentPlaybackSpeed: Double
    @State private var lastMemberSeekAtMs: Int64 = 0
    @State private var appliedInitialRoomFlags: Bool = false
    @State private var didStartWatchRoom: Bool = false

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
        tapUptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
        createWatchRoom: Bool = false,
        joinWatchRoomCode: String? = nil,
        initialPaused: Bool = false,
        initialSpeed: Double = 1.0,
        onToggleOrientation: ((_ toPortrait: Bool) -> Void)? = nil,
        onBack: @escaping (_ lastPositionSeconds: Double) -> Void
    ) {
        self.sessionStore = sessionStore
        self.initialItemId = itemId
        self.initialResumeTicks = resumeTicks
        self.createWatchRoom = createWatchRoom
        self.joinWatchRoomCode = joinWatchRoomCode
        self.initialPaused = initialPaused
        self.initialSpeed = initialSpeed
        self.onToggleOrientation = onToggleOrientation
        _watchPartyActive = State(initialValue: createWatchRoom || (joinWatchRoomCode?.isEmpty == false))
        _currentPlaybackSpeed = State(initialValue: initialSpeed)
        _fixedBaseSpeed = State(initialValue: initialSpeed)
        _showDiagOverlay = State(initialValue: sessionStore.isDiagnosticsEnabled)
        _controller = StateObject(
            wrappedValue: MpvPlayerController(
                apiClient: apiClient,
                sessionStore: sessionStore,
                itemId: itemId,
                title: title,
                resumeTicks: resumeTicks,
                isJoiningWatchRoom: (joinWatchRoomCode?.isEmpty == false),
                e2ePlaySeq: e2ePlaySeq,
                tapUptime: tapUptime
            )
        )
        _watchRoomClient = StateObject(
            wrappedValue: WatchRoomClient(
                tokenProvider: { sessionStore.getGalleryServer()?.accessToken ?? sessionStore.activeServer?.accessToken ?? "" },
                authHeaderProvider: { sessionStore.currentAuthHeader() },
                appVersionCode: sessionStore.appBuildCode
            )
        )
        self.onBack = onBack
    }

    private var currentScreenFullscreenAspect: Double {
        let bounds = UIScreen.main.bounds
        let longSide = max(bounds.width, bounds.height)
        let shortSide = max(1, min(bounds.width, bounds.height))
        return Double(longSide / shortSide)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            MpvVideoViewRepresentable(
                renderPreset: controller.activeRenderPreset,
                lockDrawableAfterFirstFrame: controller.playbackRestarted,
                pipController: pipController,
                onLayoutStats: { count, bounds, drawable, scale, nativeScale in
                    controller.updateLayoutStats(
                        count: count,
                        bounds: bounds,
                        drawable: drawable,
                        scale: scale,
                        nativeScale: nativeScale
                    )
                    if pipController.isPipActive {
                        pipController.handlePipContainerBoundsChanged(bounds)
                    }
                },
                onSampleBufferLayerReady: { sbLayer in
                    controller.attachSampleBufferLayer(sbLayer)
                },
                onLayerReady: { layer in
                    controller.attachLayerAndStart(layer)
                }
            )
            .ignoresSafeArea()

            // R2：统一手势层（单击、双击左/中/右、长按倍速及左右拖切档、横向拖 seek、左亮度、右音量、锁屏屏蔽）
            PlayerGestureOverlay(
                isLocked: isScreenLocked,
                isOverlayVisible: showOverlay,
                currentPositionProvider: { controller.livePositionSeconds },
                durationProvider: { controller.durationSeconds },
                longPressInitialSpeed: sessionStore.longPressSpeed,
                baseSpeed: fixedBaseSpeed,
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
                    if isRestrictedMemberNow {
                        showAspectToast("由房主控制播放进度")
                        return
                    }
                    let step = sessionStore.doubleTapSeekSeconds
                    let target = max(0, controller.livePositionSeconds - Double(step))
                    controller.seek(toSeconds: target)
                    emitHostState(reason: "seek", explicitPos: target)
                    showDoubleTapToast("« 后退 \(step) 秒")
                },
                onDoubleTapRight: {
                    if isRestrictedMemberNow {
                        showAspectToast("由房主控制播放进度")
                        return
                    }
                    let step = sessionStore.doubleTapSeekSeconds
                    let target = controller.durationSeconds > 0
                        ? min(controller.durationSeconds, controller.livePositionSeconds + Double(step))
                        : controller.livePositionSeconds + Double(step)
                    controller.seek(toSeconds: target)
                    emitHostState(reason: "seek", explicitPos: target)
                    showDoubleTapToast("前进 \(step) 秒 »")
                },
                onDoubleTapCenter: {
                    if isRestrictedMemberNow {
                        showAspectToast("由房主控制播放进度")
                        return
                    }
                    let nextPaused = !controller.isPaused
                    controller.setPaused(nextPaused)
                    emitHostState(reason: nextPaused ? "pause" : "play", explicitPaused: nextPaused)
                },
                onLongPressSpeedChange: { speed, badge in
                    if isRestrictedMemberNow {
                        if badge != nil {
                            showAspectToast("由房主控制播放倍速")
                        }
                        longPressSpeedBadge = nil
                        return
                    }
                    if let speed {
                        currentPlaybackSpeed = speed
                        controller.setPlaybackSpeed(speed)
                        emitHostState(reason: "speed", explicitSpeed: speed)
                    }
                    longPressSpeedBadge = badge
                },
                onSeekPreview: { primary, delta in
                    if isRestrictedMemberNow {
                        seekGesturePrimary = nil
                        seekGestureDelta = nil
                        return
                    }
                    seekGesturePrimary = primary
                    seekGestureDelta = delta
                },
                onCommitSeek: { target in
                    if isRestrictedMemberNow {
                        showAspectToast("由房主控制播放进度")
                        return
                    }
                    controller.seek(toSeconds: target)
                    emitHostState(reason: "seek", explicitPos: target)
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

            // Apple 原生 AVSampleBufferDisplayLayer 外挂字幕渲染层（无背景框，保留清晰阴影）
            if controller.isUsingSampleBufferEngine && !controller.nativeSubtitleText.isEmpty {
                VStack {
                    Spacer()
                    Text(controller.nativeSubtitleText)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .shadow(color: .black.opacity(0.9), radius: 4, x: 0, y: 1)
                        .padding(.horizontal, 28)
                        .padding(.bottom, showOverlay ? 92 : 24)
                }
                .allowsHitTesting(false)
            }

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
                    if showPlaybackSpeed {
                        Text(Self.formatLiveSpeed(controller.cacheSpeedBytesPerSec))
                            .lgTextStyle(LgType.caption1.withWeight(.semibold), tabularNums: true)
                            .foregroundColor(Color.white.opacity(0.92))
                    }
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
                        .opacity(showPlaybackSpeed ? 1 : 0)
                        .accessibilityHidden(!showPlaybackSpeed)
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
                    topControlsBar
                    Spacer(minLength: 0)
                    bottomControlsBar
                }
                .transition(.opacity)
            }

            // 一起看：收起聊天时的左下角漂浮聊天气泡
            if watchPartyActive && !chatExpanded && !floatingBubbles.isEmpty {
                VStack {
                    Spacer()
                    HStack {
                        WatchPartyFloatingBubbles(messages: floatingBubbles)
                            .padding(.leading, 20)
                            .padding(.bottom, (showOverlay && !isScreenLocked) ? 84 : 24)
                        Spacer()
                    }
                }
                .allowsHitTesting(false)
            }

            // 一起看：右侧聊天抽屉（左侧半透明遮罩拦截点击，避免穿透到手势层）
            if watchPartyActive && chatExpanded {
                HStack(spacing: 0) {
                    Color.black.opacity(0.01)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(LgMotion.fadeFast) {
                                chatExpanded = false
                            }
                        }
                    WatchPartyChatPanel(
                        messages: chatMessages,
                        onSend: { text in
                            let ok = watchRoomClient.sendChat(text)
                            if !ok {
                                showAspectToast("连接未就绪，请稍后重试")
                            }
                            return ok
                        },
                        onClose: {
                            withAnimation(LgMotion.fadeFast) {
                                chatExpanded = false
                            }
                        }
                    )
                }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            speedPopupSheet
            trackPopupSheet
            membersPopupSheet
            hostLeaveConfirmSheet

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
            startWatchRoomIfNeeded()
            scheduleOverlayAutoHide()
        }
        .task(id: "\(watchPartyActive)-\(watchRoomClient.snapshot.isHost)-\(watchRoomClient.snapshot.roomCode ?? "")") {
            guard watchPartyActive,
                  watchRoomClient.snapshot.isHost,
                  let code = watchRoomClient.snapshot.roomCode,
                  !code.isEmpty else {
                return
            }
            emitHostState(reason: "tick")
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { break }
                emitHostState(reason: "tick")
            }
        }
        .onChange(of: watchRoomClient.snapshot.latestStateSeq) { _ in
            evaluateMemberSync()
        }
        .onChange(of: controller.playbackRestarted) { restarted in
            if restarted {
                if watchPartyActive && !appliedInitialRoomFlags && joinWatchRoomCode != nil {
                    appliedInitialRoomFlags = true
                    if abs(initialSpeed - 1.0) > MemberSyncPolicy.speedEpsilon {
                        fixedBaseSpeed = initialSpeed
                        currentPlaybackSpeed = initialSpeed
                        controller.setPlaybackSpeed(initialSpeed)
                    }
                    if initialPaused && !controller.isPaused {
                        controller.setPaused(true)
                    }
                } else if !isRestrictedMemberNow && MpvPipPolicy.isCustomFixedSpeed(fixedBaseSpeed) {
                    controller.setPlaybackSpeed(fixedBaseSpeed)
                }
                lastFullscreenAspect = currentScreenFullscreenAspect
                pipController.updatePreferredContentSize(
                    aspectMode: controller.aspectMode,
                    videoWidth: controller.videoWidth,
                    videoHeight: controller.videoHeight,
                    fullscreenAspect: currentScreenFullscreenAspect
                )
                pipController.onPipExtraZoomChanged = { zoom in
                    controller.setPipVideoZoom(zoom)
                }
                pipController.onPipActiveChanged = { active in
                    controller.isPictureInPictureActive = active
                    if active {
                        if !isPortraitMode {
                            isPortraitMode = true
                            onToggleOrientation?(true)
                        }
                    } else {
                        if isPortraitMode {
                            isPortraitMode = false
                            onToggleOrientation?(false)
                        }
                    }
                }
                let allowAutoPip = !controller.isPaused && controller.errorMessage == nil
                controller.autoPipEnabled = allowAutoPip
                pipController.setAutoStartEnabled(allowAutoPip)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    pipController.prepareIfReady()
                }
                evaluateMemberSync()
            }
        }
        .onChange(of: controller.videoWidth) { _ in
            lastFullscreenAspect = currentScreenFullscreenAspect
            pipController.updatePreferredContentSize(
                aspectMode: controller.aspectMode,
                videoWidth: controller.videoWidth,
                videoHeight: controller.videoHeight,
                fullscreenAspect: currentScreenFullscreenAspect
            )
        }
        .onChange(of: canAutoHideOverlay) { allowed in
            if allowed { scheduleOverlayAutoHide() }
            else { overlayAutoHideTask?.cancel() }
        }
        .onChange(of: controller.isPaused) { paused in
            let allowAutoPip = !paused && controller.errorMessage == nil
            controller.autoPipEnabled = allowAutoPip
            pipController.setAutoStartEnabled(allowAutoPip)
        }
        .onChange(of: controller.isBuffering) { buffering in
            if !buffering {
                evaluateMemberSync()
            }
        }
        .onChange(of: showOverlay) { visible in
            controller.isControlsOverlayVisible = visible
            if visible {
                controller.syncPlaybackPositionNow()
            }
        }
        .onChange(of: showDiagOverlay) { visible in
            controller.isDiagOverlayVisible = visible
            if visible {
                controller.refreshDiagOverlayNow()
            }
        }
        .onDisappear {
            pipController.stopPipIfNeeded()
            watchRoomClient.leaveAndClose()
            restoreInitialBrightnessIfNeeded()
            doubleTapToastTask?.cancel()
            aspectToastTask?.cancel()
            overlayAutoHideTask?.cancel()
            controller.shutdown()
        }
    }

    @ViewBuilder
    private var topControlsBar: some View {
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

                if watchPartyActive {
                    WatchPartyTopPill(
                        snapshot: watchRoomClient.snapshot,
                        chatExpanded: chatExpanded,
                        hasUnreadChat: hasUnreadChat,
                        onClickMembers: {
                            showMembersSheet = true
                            scheduleOverlayAutoHide()
                        },
                        onToggleChat: {
                            withAnimation(LgMotion.fadeFast) {
                                chatExpanded.toggle()
                                if chatExpanded {
                                    hasUnreadChat = false
                                    floatingBubbles.removeAll()
                                }
                            }
                        }
                    )
                }

                speedCircleButton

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
                    pipController.updatePreferredContentSize(
                        aspectMode: next,
                        videoWidth: controller.videoWidth,
                        videoHeight: controller.videoHeight,
                        fullscreenAspect: currentScreenFullscreenAspect
                    )
                    showAspectToast("画面比例：\(next.label)")
                    scheduleOverlayAutoHide()
                }
                .accessibilityIdentifier("player_aspect_button")

                if pipController.isPipSupported {
                    LgLiquidGlassIconButton(
                        systemName: pipController.isPipActive ? "pip.exit" : "pip.enter",
                        size: 40,
                        iconSize: 18,
                        iconTint: .white,
                        darkScrim: true,
                        useMaterial: false
                    ) {
                        pipController.updatePreferredContentSize(
                            aspectMode: controller.aspectMode,
                            videoWidth: controller.videoWidth,
                            videoHeight: controller.videoHeight,
                            fullscreenAspect: currentScreenFullscreenAspect
                        )
                        pipController.onPipExtraZoomChanged = { zoom in
                            controller.setPipVideoZoom(zoom)
                        }
                        pipController.onPipActiveChanged = { active in
                            controller.isPictureInPictureActive = active
                            if active {
                                if !isPortraitMode {
                                    isPortraitMode = true
                                    onToggleOrientation?(true)
                                }
                            } else {
                                if isPortraitMode {
                                    isPortraitMode = false
                                    onToggleOrientation?(false)
                                }
                            }
                        }
                        pipController.togglePip()
                        scheduleOverlayAutoHide()
                    }
                    .accessibilityIdentifier("player_pip_button")
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }

    @ViewBuilder
    private var speedCircleButton: some View {
        let speedHighlighted = MpvPipPolicy.isCustomFixedSpeed(fixedBaseSpeed)
        let compactSpeedText: String = {
            if !speedHighlighted { return "1x" }
            if abs(fixedBaseSpeed - fixedBaseSpeed.rounded()) < 0.01 {
                return String(format: "%.0fx", fixedBaseSpeed)
            }
            return MpvPipPolicy.formatSpeedValue(fixedBaseSpeed)
        }()
        Text(compactSpeedText)
            .font(.system(size: compactSpeedText.count >= 4 ? 11 : 13, weight: .semibold))
            .monospacedDigit()
            .foregroundColor(speedHighlighted ? LgColors.tint : .white)
            .frame(width: 40, height: 40)
            .lgLiquidGlassButton(
                shape: Circle(),
                fill: LgLiquidGlassDefaults.darkFill,
                useMaterial: false
            ) {
                if isRestrictedMemberNow {
                    showAspectToast("由房主控制播放倍速")
                    return
                }
                showSpeedSheet = true
                overlayAutoHideTask?.cancel()
            }
            .accessibilityIdentifier("player_speed_button")
    }

    @ViewBuilder
    private var bottomControlsBar: some View {
        let displayPos = draggingProgress ?? controller.positionSeconds
        let rawBuffered = max(controller.bufferEndSeconds, controller.positionSeconds + max(0, controller.bufferAheadSeconds))
        let dur = max(controller.durationSeconds, 1)
        let effectiveBuffered: Double = {
            if let dragPos = draggingProgress {
                if dragPos < controller.positionSeconds - 15.0 || dragPos > rawBuffered {
                    return min(dur, max(0, dragPos))
                }
            }
            return min(dur, max(rawBuffered, displayPos))
        }()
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
                    if isRestrictedMemberNow {
                        showAspectToast("由房主控制播放进度")
                        return
                    }
                    let nextPaused = !controller.isPaused
                    controller.setPaused(nextPaused)
                    emitHostState(reason: nextPaused ? "pause" : "play", explicitPaused: nextPaused)
                    scheduleOverlayAutoHide()
                }

                Text(TimeTicks.formatSeconds(Int64(displayPos)))
                    .lgTextStyle(LgType.caption1, tabularNums: true)
                    .foregroundColor(.white)
                    .frame(minWidth: 48, alignment: .trailing)

                PlayerSeekBar(
                    value: displayPos,
                    bufferedSeconds: effectiveBuffered,
                    duration: dur,
                    onChanged: { newVal in
                        if isRestrictedMemberNow { return }
                        draggingProgress = newVal
                        overlayAutoHideTask?.cancel()
                    },
                    onDragReset: { draggingProgress = nil },
                    onEnded: { target in
                        if isRestrictedMemberNow {
                            draggingProgress = nil
                            showAspectToast("由房主控制播放进度")
                            return
                        }
                        draggingProgress = nil
                        controller.seek(toSeconds: target)
                        emitHostState(reason: "seek", explicitPos: target)
                        scheduleOverlayAutoHide()
                    }
                )
                .allowsHitTesting(controller.durationSeconds > 0)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("播放进度")
                .accessibilityValue(TimeTicks.formatSeconds(Int64(displayPos)))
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

    @ViewBuilder
    private var membersPopupSheet: some View {
        let codeSuffix = (watchRoomClient.snapshot.roomCode?.isEmpty == false)
            ? " #\(watchRoomClient.snapshot.roomCode!)"
            : ""
        LgBottomSheet(
            isPresented: $showMembersSheet,
            title: "一起看成员 (\(watchRoomClient.snapshot.members.count))\(codeSuffix)",
            initialDetent: .full,
            maxHeightRatio: 0.76
        ) {
            WatchPartyMembersSheetContent(
                hostUserId: watchRoomClient.snapshot.hostUserId,
                youUserId: watchRoomClient.snapshot.you?.userId,
                members: watchRoomClient.snapshot.members
            )
        }
    }

    @ViewBuilder
    private var hostLeaveConfirmSheet: some View {
        LgBottomSheet(
            isPresented: $showHostLeaveConfirm,
            showHeader: false,
            fitContent: true,
            maxHeightRatio: 0.56
        ) {
            VStack(alignment: .leading, spacing: 0) {
                LgGroupedRow(
                    title: "退出房间",
                    subtitle: hostLeaveConfirmMessage,
                    leadingSystemImage: "rectangle.portrait.and.arrow.right",
                    leadingIconTint: LgColors.danger,
                    titleColor: LgColors.danger,
                    showDivider: true,
                    onClick: {
                        showHostLeaveConfirm = false
                        performExitPlayer()
                    }
                )
                LgGroupedRow(
                    title: "留下",
                    leadingSystemImage: "xmark.circle",
                    leadingIconTint: LgColors.label2,
                    showDivider: false,
                    onClick: { showHostLeaveConfirm = false }
                )
            }
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var speedPopupSheet: some View {
        LgBottomSheet(
            isPresented: $showSpeedSheet,
            showHeader: false,
            fitContent: true,
            maxHeightRatio: 0.68
        ) {
            let speedColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
            LazyVGrid(columns: speedColumns, spacing: 8) {
                ForEach(PlaybackSpeedSession.presetSpeeds, id: \.self) { speed in
                    let selected = abs(speed - fixedBaseSpeed) < 0.01
                    Button {
                        fixedBaseSpeed = speed
                        currentPlaybackSpeed = speed
                        controller.setPlaybackSpeed(speed)
                        emitHostState(reason: "speed", explicitSpeed: speed)
                        showAspectToast("倍速 \(MpvPipPolicy.formatSpeedValue(speed))")
                        showSpeedSheet = false
                        scheduleOverlayAutoHide()
                    } label: {
                        Text(MpvPipPolicy.formatSpeedValue(speed))
                            .lgTextStyle(
                                LgType.subhead.withWeight(selected ? .semibold : .medium),
                                tabularNums: true
                            )
                            .foregroundColor(selected ? LgColors.tint : LgColors.label)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(
                                selected ? LgColors.tint.opacity(0.22) : Color.white.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(
                                        selected ? LgColors.tint : Color.white.opacity(0.10),
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var trackPopupSheet: some View {
        LgBottomSheet(
            isPresented: $showTrackSheet,
            showHeader: false,
            initialDetent: .full,
            maxHeightRatio: 0.72
        ) {
            VStack(alignment: .leading, spacing: 0) {
                if controller.audioTracks.count > 1 {
                    Text("字幕")
                        .lgTextStyle(LgType.caption1.withWeight(.medium))
                        .foregroundColor(LgColors.label2)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                }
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
                if controller.subtitleTracks.isEmpty {
                    Text("当前影片暂无可用字幕")
                        .lgTextStyle(LgType.footnote)
                        .foregroundColor(LgColors.label2)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                if controller.audioTracks.count > 1 {
                    Rectangle()
                        .fill(LgColors.separator)
                        .frame(height: LgSpacing.hairline)
                        .padding(.vertical, 4)
                    Text("音轨")
                        .lgTextStyle(LgType.caption1.withWeight(.medium))
                        .foregroundColor(LgColors.label2)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .padding(.bottom, 4)
                    ForEach(Array(controller.audioTracks.enumerated()), id: \.element.id) { idx, track in
                        LgGroupedRow(
                            title: track.displayLabel(),
                            leadingSystemImage: track.isSelected ? "checkmark.circle.fill" : "waveform",
                            leadingIconTint: track.isSelected ? LgColors.tint : nil,
                            titleColor: track.isSelected ? LgColors.tint : nil,
                            trailing: track.isSelected ? .value(text: "✓", color: LgColors.tint) : .none,
                            showDivider: idx < controller.audioTracks.count - 1,
                            onClick: {
                                controller.selectAudioTrack(id: track.id)
                                showTrackSheet = false
                            }
                        )
                    }
                }
            }
        }
    }

    // 从首帧可见、手势结束或菜单关闭后重新计时，避免等待起播时用尽操作时间。
    private var canAutoHideOverlay: Bool {
        showOverlay && !isScreenLocked && controller.playbackRestarted
            && !controller.isLoading && !controller.isBuffering && !controller.isPaused
            && !showTrackSheet && !showSpeedSheet && !showMembersSheet && !showHostLeaveConfirm
            && draggingProgress == nil && seekGesturePrimary == nil
            && levelHudText == nil && longPressSpeedBadge == nil
    }

    private func scheduleOverlayAutoHide() {
        overlayAutoHideTask?.cancel()
        guard canAutoHideOverlay else { return }
        overlayAutoHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            guard canAutoHideOverlay else { return }
            withAnimation(LgMotion.fadeFast) { showOverlay = false }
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

    private var isRestrictedMemberNow: Bool {
        watchPartyActive && !watchRoomClient.snapshot.isHost
    }

    private var hostLeaveConfirmMessage: String {
        let myId = watchRoomClient.snapshot.you?.userId
        let nextHost = watchRoomClient.snapshot.members.first { $0.userId != myId }
        if let name = nextHost?.name, !name.isEmpty {
            return "你是房主，退出后房主交给 \(name)"
        }
        return "退出后房间解散"
    }

    private func startWatchRoomIfNeeded() {
        guard watchPartyActive, !didStartWatchRoom else { return }
        didStartWatchRoom = true
        watchRoomClient.onEvent = { event in
            switch event {
            case let .chatReceived(msg):
                chatMessages = Array((chatMessages + [msg]).suffix(100))
                if !chatExpanded {
                    hasUnreadChat = true
                    floatingBubbles = Array((floatingBubbles + [msg]).suffix(3))
                    let msgId = msg.id
                    Task {
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        await MainActor.run {
                            floatingBubbles.removeAll { $0.id == msgId }
                        }
                    }
                }
            case .hostBecameSelf:
                showAspectToast("你成为房主了")
            case let .hostChanged(newHostName):
                showAspectToast("房主已交接给 \(newHostName)")
            case .replaced:
                showAspectToast("你在另一台设备进入了房间")
                watchPartyActive = false
                chatExpanded = false
                showMembersSheet = false
                showHostLeaveConfirm = false
            case .roomClosed:
                showAspectToast("房间已解散")
                watchPartyActive = false
                chatExpanded = false
                showMembersSheet = false
                showHostLeaveConfirm = false
            case let .accessDenied(_, message, _):
                showAspectToast(message.isEmpty ? "暂时无法使用一起看" : message)
                watchPartyActive = false
                chatExpanded = false
                showMembersSheet = false
                showHostLeaveConfirm = false
            case let .serverError(code, message):
                if !message.isEmpty {
                    showAspectToast(message)
                }
                if code == "room_not_found" {
                    watchPartyActive = false
                }
            }
        }
        if createWatchRoom {
            let startSec = ResumeOffsetPolicy.effectiveStartSeconds(resumePositionTicks: initialResumeTicks, isJoiningWatchRoom: false)
            watchRoomClient.connectAndCreate(
                itemId: initialItemId,
                positionSec: startSec,
                paused: false,
                speed: 1.0
            )
        } else if let code = joinWatchRoomCode, !code.isEmpty {
            watchRoomClient.connectAndJoin(roomCode: code)
        }
    }

    private func emitHostState(
        reason: String,
        explicitPos: Double? = nil,
        explicitPaused: Bool? = nil,
        explicitSpeed: Double? = nil
    ) {
        guard watchPartyActive,
              watchRoomClient.snapshot.isHost,
              let code = watchRoomClient.snapshot.roomCode,
              !code.isEmpty else {
            return
        }
        let pos = explicitPos ?? controller.positionSeconds
        let paused = explicitPaused ?? controller.isPaused
        let speed = explicitSpeed ?? currentPlaybackSpeed
        watchRoomClient.sendState(
            itemId: initialItemId,
            positionSec: pos,
            paused: paused,
            speed: speed,
            reason: reason
        )
    }

    private func evaluateMemberSync() {
        guard watchPartyActive, !watchRoomClient.snapshot.isHost else { return }
        guard let remote = watchRoomClient.snapshot.latestState else { return }
        let nowMs = Int64((ProcessInfo.processInfo.systemUptime * 1000.0).rounded())
        let action = MemberSyncPolicy.evaluate(
            MemberSyncInput(
                remoteItemId: remote.itemId,
                remotePositionSec: remote.positionSec,
                remotePaused: remote.paused,
                remoteSpeed: remote.speed,
                remoteAgeMs: remote.ageMs,
                stateReceivedAtMs: watchRoomClient.snapshot.latestStateReceivedAtMs,
                nowMs: nowMs,
                localItemId: initialItemId,
                localPositionSec: controller.positionSeconds,
                localPaused: controller.isPaused,
                localSpeed: currentPlaybackSpeed,
                firstFrameRendered: controller.playbackRestarted,
                isBuffering: controller.isBuffering,
                lastSeekAtMs: lastMemberSeekAtMs
            )
        )
        if let spd = action.setSpeed {
            currentPlaybackSpeed = spd
            controller.setPlaybackSpeed(spd)
        }
        if let shouldPause = action.setPaused {
            controller.setPaused(shouldPause)
        }
        if let targetSec = action.seekToSec {
            lastMemberSeekAtMs = nowMs
            controller.seek(toSeconds: targetSec)
        }
    }

    private func exitPlayer() {
        if watchPartyActive && watchRoomClient.snapshot.isHost && watchRoomClient.snapshot.roomCode != nil {
            showHostLeaveConfirm = true
            return
        }
        performExitPlayer()
    }

    private func performExitPlayer() {
        watchRoomClient.leaveAndClose()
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
    var onDragReset: () -> Void
    var onEnded: (Double) -> Void

    @GestureState private var isDragging: Bool = false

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
            let trackH: CGFloat = isDragging ? 8 : 5
            let knobSize: CGFloat = isDragging ? 16 : 12
            ZStack(alignment: .leading) {
                // 未缓冲底轨 白 16%
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.16))
                    .frame(width: w, height: trackH)

                // 已缓冲段 白 55%
                if bufW > 0 {
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.55))
                        .frame(width: min(w, bufW), height: trackH)
                }

                // 已播放段 白 96%
                if thumbX > 0 {
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.96))
                        .frame(width: min(w, thumbX), height: trackH)
                }

                // 跟手拖动手柄圆点（指哪打哪，不随动画偏移）
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.45), radius: 2, x: 0, y: 1)
                    .frame(width: knobSize, height: knobSize)
                    .offset(x: min(max(0, thumbX - knobSize / 2), max(0, w - knobSize)))
            }
            .frame(width: w, height: 44, alignment: .leading)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("lg_seek_bar"))
                    .updating($isDragging) { _, active, _ in active = true }
                    .onChanged { g in
                        let pct = min(max(Double(g.location.x / w), 0), 1)
                        onChanged(pct * duration)
                    }
                    .onEnded { g in
                        let pct = min(max(Double(g.location.x / w), 0), 1)
                        onEnded(pct * duration)
                    }
            )
        }
        .coordinateSpace(name: "lg_seek_bar")
        .frame(height: 44)
        // 系统中断拖动时不会调用 onEnded，清除预览且不提交跳转。
        .onChange(of: isDragging) { active in
            if !active { onDragReset() }
        }
        .onDisappear { onDragReset() }
    }
}
