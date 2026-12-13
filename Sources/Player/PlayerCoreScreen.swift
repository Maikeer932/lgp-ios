import SwiftUI
import UIKit

/// T6 播放页（libmpv 横屏全屏直连核心；T7 将替换为完整液态玻璃控件与全部手势）。
struct PlayerCoreScreen: View {
    @StateObject private var controller: MpvPlayerController
    var onBack: () -> Void

    @State private var showOverlay: Bool = true
    @State private var draggingProgress: Double? = nil

    init(
        apiClient: EmbyApiClient,
        sessionStore: SessionStore,
        itemId: String,
        title: String,
        resumeTicks: Int64 = 0,
        onBack: @escaping () -> Void
    ) {
        _controller = StateObject(
            wrappedValue: MpvPlayerController(
                apiClient: apiClient,
                sessionStore: sessionStore,
                itemId: itemId,
                title: title,
                resumeTicks: resumeTicks
            )
        )
        self.onBack = onBack
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            MpvVideoViewRepresentable { layer in
                controller.attachLayerAndStart(layer)
            }
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(LgMotion.fadeFast) {
                    showOverlay.toggle()
                }
            }

            if controller.isLoading || controller.isBuffering {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.2)
            }

            if let err = controller.errorMessage {
                VStack(spacing: 14) {
                    Text(err)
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
                        Spacer()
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

                        Text(TimeTicks.formatSeconds(Int64(controller.durationSeconds)))
                            .lgTextStyle(LgType.caption1, tabularNums: true)
                            .foregroundColor(LgColors.label2)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
                }
                .transition(.opacity)
            }

            // 仅在 -e2e-reset 模式下挂载播放器状态探针（不输出片名）
            if CommandLine.arguments.contains("-e2e-reset") {
                let errClean = (controller.errorMessage ?? "")
                    .replacingOccurrences(of: ";", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                let probe = String(
                    format: "state=%@;pos=%.2f;restart=%d;startup=%.2f;sid=%@;cnSub=%d;err=%@",
                    controller.probeStateString,
                    controller.positionSeconds,
                    controller.playbackRestarted ? 1 : 0,
                    controller.startupElapsedSeconds,
                    controller.activeSubtitleId,
                    controller.isChineseSubtitleSelected ? 1 : 0,
                    errClean
                )
                Text(probe)
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("lg_e2e_player_probe")
                    .accessibilityValue(probe)
            }
        }
        .statusBarHidden(true)
        .lgHideNavBarWithSwipeBack()
        .onAppear {
            requestOrientation(.landscape)
        }
        .onDisappear {
            controller.shutdown()
            requestOrientation(.portrait)
        }
    }

    private func exitPlayer() {
        controller.shutdown()
        requestOrientation(.portrait)
        onBack()
    }

    private func requestOrientation(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}
