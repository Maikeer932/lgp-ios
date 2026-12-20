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
}

/// 基于 iOS 15+ `AVPictureInPictureVideoCallViewController` 的 libmpv Metal 画中画控制器：
/// - 直接承载 `MpvMetalLayerView`，0 转码/0 重连，完整支持 MKV/MP4/ASS 字幕/固定倍速/填满屏幕裁切；
/// - 原生支持 iOS 双指捏合放大缩小、自由拖动与切后台自动进小窗。
@MainActor
final class MpvPipController: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    @Published private(set) var isPipSupported: Bool = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var isPipActive: Bool = false

    private var pipController: AVPictureInPictureController?
    private var pipCallVC: AVPictureInPictureVideoCallViewController?
    private weak var hostContainerView: UIView?
    private weak var metalView: MpvMetalLayerView?

    func attach(hostContainerView: UIView, metalView: MpvMetalLayerView) {
        self.hostContainerView = hostContainerView
        self.metalView = metalView
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isPipSupported = false
            return
        }
        isPipSupported = true

        if pipController == nil {
            let callVC = AVPictureInPictureVideoCallViewController()
            callVC.view.backgroundColor = .black
            callVC.preferredContentSize = CGSize(width: 1000, height: 563)
            let source = AVPictureInPictureController.ContentSource(
                activeVideoCallSourceView: hostContainerView,
                contentViewController: callVC
            )
            let ctrl = AVPictureInPictureController(contentSource: source)
            ctrl.delegate = self
            ctrl.canStartPictureInPictureAutomaticallyFromInline = true
            self.pipCallVC = callVC
            self.pipController = ctrl
        }
    }

    func updatePreferredContentSize(
        aspectMode: VideoAspectMode,
        videoWidth: Int,
        videoHeight: Int,
        fullscreenAspect: Double
    ) {
        let size = MpvPipPolicy.computePreferredContentSize(
            aspectMode: aspectMode,
            videoWidth: videoWidth,
            videoHeight: videoHeight,
            fullscreenAspect: fullscreenAspect
        )
        if let callVC = pipCallVC, callVC.preferredContentSize != size {
            callVC.preferredContentSize = size
        }
    }

    func setAutoStartEnabled(_ enabled: Bool) {
        pipController?.canStartPictureInPictureAutomaticallyFromInline = enabled
    }

    func togglePip() {
        guard let ctrl = pipController else { return }
        if ctrl.isPictureInPictureActive {
            ctrl.stopPictureInPicture()
        } else if ctrl.isPictureInPicturePossible {
            ctrl.startPictureInPicture()
        }
    }

    func stopPipIfNeeded() {
        if let ctrl = pipController, ctrl.isPictureInPictureActive {
            ctrl.stopPictureInPicture()
        }
        restoreMetalViewToHost()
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
    }

    private func restoreMetalViewToHost() {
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
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor in
            self.isPipActive = true
            self.moveMetalViewToPip()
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
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        Task { @MainActor in
            self.restoreMetalViewToHost()
            completionHandler(true)
        }
    }
}
