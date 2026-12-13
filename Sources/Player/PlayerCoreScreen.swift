import SwiftUI
import UIKit

/// T6 播放页（libmpv 横屏全屏直连核心；T7 将替换为完整液态玻璃控件与全部手势）。
struct PlayerCoreScreen: View {
    @StateObject private var controller: MpvPlayerController
    var onBack: (_ lastPositionSeconds: Double) -> Void

    @State private var showOverlay: Bool = true
    @State private var showDiagOverlay: Bool = false
    @State private var showTrackSheet: Bool = false
    @State private var draggingProgress: Double? = nil
    @State private var storedRenderPreset: PlayerRenderPreset = PlayerRenderPreset.stored

    init(
        apiClient: EmbyApiClient,
        sessionStore: SessionStore,
        itemId: String,
        title: String,
        resumeTicks: Int64 = 0,
        e2ePlaySeq: Int = 0,
        onBack: @escaping (_ lastPositionSeconds: Double) -> Void
    ) {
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
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(LgMotion.fadeFast) {
                    showOverlay.toggle()
                }
            }
            .overlay {
                ThreeFingerTapOverlay {
                    withAnimation(LgMotion.fadeFast) {
                        showDiagOverlay.toggle()
                    }
                }
                .ignoresSafeArea()
            }

            if controller.isLoading || controller.isBuffering {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.2)
            }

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

            if showOverlay {
                LgGlassContainer(spacing: 12) {
                    VStack {
                        // 顶栏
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
                        if !controller.audioTracks.isEmpty || !controller.subtitleTracks.isEmpty {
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
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 16)

                    Spacer()

                    // 底栏：播放/暂停 + 进度条 + 时间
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
                        }

                        Text(TimeTicks.formatSeconds(Int64(draggingProgress ?? controller.positionSeconds)))
                            .lgTextStyle(LgType.caption1, tabularNums: true)
                            .foregroundColor(.white)

                        Slider(
                            value: Binding(
                                get: { draggingProgress ?? controller.positionSeconds },
                                set: { draggingProgress = $0 }
                            ),
                            in: 0...max(controller.durationSeconds, 1),
                            onEditingChanged: { editing in
                                if !editing, let target = draggingProgress {
                                    draggingProgress = nil
                                    controller.seek(toSeconds: target)
                                }
                            }
                        )
                        .tint(.white)
                        .accessibilityIdentifier("player_seek_slider")

                        Text(TimeTicks.formatSeconds(Int64(controller.durationSeconds)))
                            .lgTextStyle(LgType.caption1, tabularNums: true)
                            .foregroundColor(LgColors.label2)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                    }
                }
                .transition(.opacity)
            }

            // M2-E：音轨与字幕切换弹层（直接调用 controller.selectAudioTrack / selectSubtitleTrack）
            LgBottomSheet(
                isPresented: $showTrackSheet,
                title: "音轨与字幕",
                fitContent: true,
                maxHeightRatio: 0.78
            ) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        if !controller.audioTracks.isEmpty {
                            Text("音轨")
                                .lgTextStyle(LgType.footnote.withWeight(.semibold))
                                .foregroundColor(LgColors.label2)
                                .padding(.horizontal, 16)
                            LgGroupedSection {
                                ForEach(Array(controller.audioTracks.enumerated()), id: \.element.id) { idx, track in
                                    LgGroupedRow(
                                        title: track.displayLabel(),
                                        leadingSystemImage: track.isSelected ? "checkmark.circle.fill" : "speaker.wave.2",
                                        showDivider: idx < controller.audioTracks.count - 1,
                                        onClick: {
                                            controller.selectAudioTrack(id: track.id)
                                            showTrackSheet = false
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, 16)
                        }

                        if !controller.subtitleTracks.isEmpty {
                            Text("字幕")
                                .lgTextStyle(LgType.footnote.withWeight(.semibold))
                                .foregroundColor(LgColors.label2)
                                .padding(.horizontal, 16)
                            LgGroupedSection {
                                LgGroupedRow(
                                    title: "关闭字幕",
                                    leadingSystemImage: controller.activeSubtitleId == "no" ? "checkmark.circle.fill" : "nosign",
                                    showDivider: true,
                                    onClick: {
                                        controller.selectSubtitleTrack(id: nil)
                                        showTrackSheet = false
                                    }
                                )
                                ForEach(Array(controller.subtitleTracks.enumerated()), id: \.element.id) { idx, track in
                                    LgGroupedRow(
                                        title: track.displayLabel(),
                                        leadingSystemImage: track.isSelected ? "checkmark.circle.fill" : "captions.bubble",
                                        showDivider: idx < controller.subtitleTracks.count - 1,
                                        onClick: {
                                            controller.selectSubtitleTrack(id: track.id)
                                            showTrackSheet = false
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, 16)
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
                    format: "state=%@;pos=%.2f;dur=%.2f;restart=%d;startup=%.2f;sid=%@;cnSub=%d;dlMB=%.2f;hwdec=%@;err=%@",
                    controller.probeStateString,
                    controller.positionSeconds,
                    controller.durationSeconds,
                    controller.playbackRestarted ? 1 : 0,
                    controller.startupElapsedSeconds,
                    controller.activeSubtitleId,
                    controller.isChineseSubtitleSelected ? 1 : 0,
                    controller.downloadedMB,
                    hwClean,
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
        .onChange(of: showDiagOverlay) { visible in
            controller.isDiagOverlayVisible = visible
            if visible {
                controller.refreshDiagOverlayNow()
            }
        }
        .onDisappear {
            controller.shutdown()
        }
    }

    private func exitPlayer() {
        E2ETraceBuffer.markPlayerStage(seq: controller.e2ePlaySeq, stage: .backTap)
        let lastPos = controller.positionSeconds
        controller.shutdown()
        onBack(lastPos)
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

/// 三指单击手势透传层（用于播放页切换诊断浮层，不拦截单指点击与双指手势）。
private struct ThreeFingerTapOverlay: UIViewRepresentable {
    let onThreeFingerTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onThreeFingerTap: onThreeFingerTap)
    }

    func makeUIView(context: Context) -> PassThroughView {
        let view = PassThroughView()
        view.backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap))
        tap.numberOfTouchesRequired = 3
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ uiView: PassThroughView, context: Context) {
        context.coordinator.onThreeFingerTap = onThreeFingerTap
    }

    final class PassThroughView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let count = event?.allTouches?.count ?? 0
            return count >= 3 ? self : nil
        }
    }

    final class Coordinator: NSObject {
        var onThreeFingerTap: () -> Void
        init(onThreeFingerTap: @escaping () -> Void) {
            self.onThreeFingerTap = onThreeFingerTap
        }
        @objc func handleTap() {
            onThreeFingerTap()
        }
    }
}
