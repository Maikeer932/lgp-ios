import AVFoundation
import AVKit
import CoreGraphics
import Foundation
import UIKit

/// 纯 Swift 画中画与固定倍速策略（与安卓 PipPolicy 1:1 对齐，支持单元测试）。
enum MpvPipPolicy {
    static let minAspectRatio: Double = 0.42
    static let maxAspectRatio: Double = 2.38
    static let defaultWidth: CGFloat = 1920
    static let defaultHeight: CGFloat = 1080

    static func computePreferredContentSize(
        aspectMode: VideoAspectMode,
        videoWidth: Int,
        videoHeight: Int,
        fullscreenAspect: Double
    ) -> CGSize {
        let videoRatio: Double = {
            if videoWidth > 0 && videoHeight > 0 {
                return Double(videoWidth) / Double(videoHeight)
            }
            return 16.0 / 9.0
        }()
        let targetRatio: Double = {
            switch aspectMode {
            case .fill:
                if fullscreenAspect.isFinite && fullscreenAspect > 0.5 {
                    return fullscreenAspect
                }
                return videoRatio
            case .ratio16_9:
                return 16.0 / 9.0
            case .ratio4_3:
                return 4.0 / 3.0
            default:
                return videoRatio
            }
        }()
        let clamped = min(max(targetRatio, minAspectRatio), maxAspectRatio)
        let width: CGFloat = 1000
        let height = (width / CGFloat(clamped)).rounded()
        return CGSize(width: width, height: max(height, 100))
    }

    static func isCustomFixedSpeed(_ speed: Double) -> Bool {
        speed.isFinite && abs(speed - 1.0) >= 0.01
    }

    static func formatSpeedValue(_ speed: Double) -> String {
        if abs(speed - speed.rounded()) < 0.001 {
            return String(format: "%.1fx", speed)
        }
        var s = String(format: "%.2f", speed)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return "\(s)x"
    }

    static func formatFixedSpeedButtonLabel(_ speed: Double) -> String {
        isCustomFixedSpeed(speed) ? formatSpeedValue(speed) : "倍速"
    }

    /// 计算画中画窗口内需要额外叠加的 libmpv `video-zoom`（log2 线性缩放倍率）。
    /// iOS 系统经常会把 PiP 窗口比例钳制在约 16:9（窄于 iPhone 19.5:9 全屏），
    /// 此时单靠 `panscan=1.0` 对 16:9 视频几乎零裁切，会导致角落水印漏出；
    /// 通过补齐 `fullscreenAspect / max(pipRatio, videoRatio)` 的缩放倍率，
    /// 让画中画在 `.fill` 模式下无论系统窗口是什么比例，都保持与全屏一致的边缘裁切幅度。
    static func computePipExtraVideoZoom(
        aspectMode: VideoAspectMode,
        videoWidth: Int,
        videoHeight: Int,
        fullscreenAspect: Double,
        pipContainerWidth: Double,
        pipContainerHeight: Double
    ) -> Double {
        guard aspectMode == .fill else { return 0.0 }
        guard fullscreenAspect.isFinite, fullscreenAspect > 0.5 else { return 0.0 }
        guard pipContainerWidth > 1.0, pipContainerHeight > 1.0 else { return 0.0 }
        let videoRatio: Double = {
            if videoWidth > 0 && videoHeight > 0 {
                return Double(videoWidth) / Double(videoHeight)
            }
            return 16.0 / 9.0
        }()
        let pipRatio = pipContainerWidth / pipContainerHeight
        guard pipRatio.isFinite, pipRatio > 0.1 else { return 0.0 }

        var neededScale: Double = 1.0
        if fullscreenAspect > videoRatio + 0.01 {
            if pipRatio < fullscreenAspect - 0.01 {
                neededScale = fullscreenAspect / max(pipRatio, videoRatio)
            }
        } else if fullscreenAspect < videoRatio - 0.01 {
            if pipRatio > fullscreenAspect + 0.01 {
                neededScale = min(pipRatio, videoRatio) / fullscreenAspect
            }
        }
        guard neededScale > 1.005 else { return 0.0 }
        return min(max(log2(neededScale), 0.0), 1.0)
    }
}

/// 基于 iOS 15+ `AVPictureInPictureVideoCallViewController` 的 libmpv Metal 画中画控制器：
/// - 严格懒加载：仅在宿主视图已进 UIWindow 且首帧就绪 / 用户触发时初始化，避免进入播放页闪退；
/// - 直接承载 `MpvMetalLayerView`，支持 MKV/MP4/ASS 字幕/固定倍速/填满屏幕裁切与双指捏合缩放。
@MainActor
final class MpvPipController: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var isPipSupported: Bool = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var isPipActive: Bool = false
    var onPipActiveChanged: ((Bool) -> Void)? = nil
    var onPipExtraZoomChanged: ((Double) -> Void)? = nil

    private var pipController: AVPictureInPictureController?
    private var pipCallVC: AVPictureInPictureVideoCallViewController?
    private weak var hostContainerView: UIView?
    private weak var metalView: MpvMetalLayerView?
    private var latestPreferredSize: CGSize = CGSize(width: 1000, height: 563)
    private var latestAspectMode: VideoAspectMode = .fit
    private var latestVideoWidth: Int = 0
    private var latestVideoHeight: Int = 0
    private var latestFullscreenAspect: Double = 0.0
    private var lastAppliedPipExtraZoom: Double = 0.0
    private var autoStartDesired: Bool = false

    func bindViews(hostContainerView: UIView, metalView: MpvMetalLayerView) {
        self.hostContainerView = hostContainerView
        self.metalView = metalView
    }

    /// 仅在 hostContainerView.window != nil 时安全创建 AVPictureInPictureController。
    @discardableResult
    func prepareIfReady() -> Bool {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            return false
        }
        if pipController != nil {
            return true
        }
        guard let host = hostContainerView, host.window != nil, metalView != nil else {
            return false
        }

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.allowAirPlay])
        try? session.setActive(true)

        let callVC = AVPictureInPictureVideoCallViewController()
        callVC.view.backgroundColor = .black
        callVC.preferredContentSize = latestPreferredSize
        let source = AVPictureInPictureController.ContentSource(
            activeVideoCallSourceView: host,
            contentViewController: callVC
        )
        let ctrl = AVPictureInPictureController(contentSource: source)
        ctrl.delegate = self
        ctrl.canStartPictureInPictureAutomaticallyFromInline = autoStartDesired
        self.pipCallVC = callVC
        self.pipController = ctrl
        return true
    }

    func updatePreferredContentSize(
        aspectMode: VideoAspectMode,
        videoWidth: Int,
        videoHeight: Int,
        fullscreenAspect: Double
    ) {
        latestAspectMode = aspectMode
        latestVideoWidth = videoWidth
        latestVideoHeight = videoHeight
        latestFullscreenAspect = fullscreenAspect
        let size = MpvPipPolicy.computePreferredContentSize(
            aspectMode: aspectMode,
            videoWidth: videoWidth,
            videoHeight: videoHeight,
            fullscreenAspect: fullscreenAspect
        )
        latestPreferredSize = size
        if let callVC = pipCallVC, callVC.preferredContentSize != size {
            callVC.preferredContentSize = size
        }
        if isPipActive, let bounds = pipCallVC?.view.bounds.size {
            syncPipExtraZoom(containerSize: bounds)
        }
    }

    func handlePipContainerBoundsChanged(_ size: CGSize) {
        guard isPipActive else { return }
        syncPipExtraZoom(containerSize: size)
    }

    private func syncPipExtraZoom(containerSize: CGSize) {
        let zoom = MpvPipPolicy.computePipExtraVideoZoom(
            aspectMode: latestAspectMode,
            videoWidth: latestVideoWidth,
            videoHeight: latestVideoHeight,
            fullscreenAspect: latestFullscreenAspect,
            pipContainerWidth: Double(containerSize.width),
            pipContainerHeight: Double(containerSize.height)
        )
        applyPipExtraZoom(zoom)
    }

    private func applyPipExtraZoom(_ zoom: Double) {
        if abs(zoom - lastAppliedPipExtraZoom) < 0.002 {
            return
        }
        lastAppliedPipExtraZoom = zoom
        onPipExtraZoomChanged?(zoom)
    }

    func setAutoStartEnabled(_ enabled: Bool) {
        autoStartDesired = enabled
        pipController?.canStartPictureInPictureAutomaticallyFromInline = enabled
    }

    func togglePip() {
        let ready = prepareIfReady()
        guard ready, let ctrl = pipController else { return }
        if ctrl.isPictureInPictureActive {
            ctrl.stopPictureInPicture()
        } else if ctrl.isPictureInPicturePossible {
            ctrl.startPictureInPicture()
        } else {
            // 首次刚创建 AVPictureInPictureController 时，等 0.15s 让系统完成 isPictureInPicturePossible 就绪
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, let c = self.pipController else { return }
                if !c.isPictureInPictureActive && c.isPictureInPicturePossible {
                    c.startPictureInPicture()
                }
            }
        }
    }

    func stopPipIfNeeded() {
        if let ctrl = pipController, ctrl.isPictureInPictureActive {
            ctrl.stopPictureInPicture()
        }
        restoreMetalViewToHost()
        pipController?.delegate = nil
        pipController = nil
        pipCallVC = nil
        isPipActive = false
    }

    private func moveMetalViewToPip() {
        guard let metalView, let callView = pipCallVC?.view else { return }
        if metalView.superview !== callView {
            metalView.removeFromSuperview()
            metalView.frame = callView.bounds
            metalView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            callView.addSubview(metalView)
            callView.setNeedsLayout()
            callView.layoutIfNeeded()
        }
        syncPipExtraZoom(containerSize: callView.bounds.size)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isPipActive, let size = self.pipCallVC?.view.bounds.size else { return }
            self.syncPipExtraZoom(containerSize: size)
        }
    }

    private func restoreMetalViewToHost() {
        applyPipExtraZoom(0.0)
        guard let metalView, let host = hostContainerView else { return }
        if metalView.superview !== host {
            metalView.removeFromSuperview()
            metalView.frame = host.bounds
            metalView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            host.addSubview(metalView)
            host.setNeedsLayout()
            host.layoutIfNeeded()
        }
    }

    // MARK: - AVPictureInPictureControllerDelegate

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor in
            self.isPipActive = true
            self.moveMetalViewToPip()
            self.onPipActiveChanged?(true)
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor in
            self.isPipActive = true
            self.moveMetalViewToPip()
            self.onPipActiveChanged?(true)
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor in
            self.isPipActive = false
            self.restoreMetalViewToHost()
        }
    }

    nonisolated func pictureInPictureControllerWillStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor in
            self.restoreMetalViewToHost()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor in
            self.isPipActive = false
            self.restoreMetalViewToHost()
            self.onPipActiveChanged?(false)
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        Task { @MainActor in
            self.restoreMetalViewToHost()
            self.onPipActiveChanged?(false)
            completionHandler(true)
        }
    }
}
