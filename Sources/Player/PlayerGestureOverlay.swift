import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// R2：统一播放页手势层（全原生 UIGestureRecognizer 架构，彻底适配 iOS 16–26 UIHostingController）。
/// 支持：单击显隐、双击左/中/右（快退/暂停/快进）、长按倍速及左右拖切档(1.5/2/3x)、
/// 横向拖动预览+松手 seek、左半屏亮度、右半屏音量、三指单击诊断、锁屏屏蔽。
struct PlayerGestureOverlay: UIViewRepresentable {
    var isLocked: Bool
    var isOverlayVisible: Bool = false
    var currentPositionProvider: () -> Double
    var durationProvider: () -> Double
    var longPressInitialSpeed: Double
    var baseSpeed: Double = 1.0

    var onSingleTap: () -> Void
    var onToggleUnlockButton: () -> Void
    var onDoubleTapLeft: () -> Void
    var onDoubleTapRight: () -> Void
    var onDoubleTapCenter: () -> Void
    var onLongPressSpeedChange: (_ speed: Double?, _ badgeText: String?) -> Void
    var onSeekPreview: (_ primary: String?, _ delta: String?) -> Void
    var onCommitSeek: (_ targetSec: Double) -> Void
    var onLevelHud: (_ text: String?) -> Void
    var onThreeFingerTap: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> GestureSurfaceView {
        let view = GestureSurfaceView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = true
        view.isMultipleTouchEnabled = true
        view.isAccessibilityElement = false
        view.accessibilityIdentifier = "player_gesture_layer"
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: GestureSurfaceView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.syncBaseSpeed(baseSpeed)
        uiView.coordinator = context.coordinator
    }

    final class GestureSurfaceView: UIView, UIGestureRecognizerDelegate {
        weak var coordinator: Coordinator?

        // iOS 16–26 要求 MPVolumeView 处于窗口内、保持正常尺寸且 alpha >= 0.01 才会激活内部 MPVolumeSlider
        private let hiddenVolumeView: MPVolumeView = {
            let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 120, height: 40))
            v.showsVolumeSlider = true
            v.alpha = 0.01
            v.isUserInteractionEnabled = false
            return v
        }()

        private var cachedVolumeFraction: Float = 0.5

        private lazy var singleTapRecognizer: UITapGestureRecognizer = {
            let r = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
            r.numberOfTapsRequired = 1
            r.numberOfTouchesRequired = 1
            r.cancelsTouchesInView = false
            r.delegate = self
            return r
        }()

        private lazy var doubleTapRecognizer: UITapGestureRecognizer = {
            let r = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
            r.numberOfTapsRequired = 2
            r.numberOfTouchesRequired = 1
            r.cancelsTouchesInView = false
            r.delegate = self
            return r
        }()

        private lazy var threeFingerTapRecognizer: UITapGestureRecognizer = {
            let r = UITapGestureRecognizer(target: self, action: #selector(handleThreeFingerTap(_:)))
            r.numberOfTapsRequired = 1
            r.numberOfTouchesRequired = 3
            r.cancelsTouchesInView = false
            r.delegate = self
            return r
        }()

        private lazy var longPressRecognizer: UILongPressGestureRecognizer = {
            let r = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
            r.minimumPressDuration = 0.35
            r.allowableMovement = 24
            r.numberOfTouchesRequired = 1
            r.cancelsTouchesInView = false
            r.delegate = self
            return r
        }()

        private lazy var panRecognizer: UIPanGestureRecognizer = {
            let p = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            p.minimumNumberOfTouches = 1
            p.maximumNumberOfTouches = 1
            p.cancelsTouchesInView = false
            p.delegate = self
            return p
        }()

        override init(frame: CGRect) {
            super.init(frame: frame)
            addSubview(hiddenVolumeView)
            hiddenVolumeView.layoutIfNeeded()
            cachedVolumeFraction = AVAudioSession.sharedInstance().outputVolume

            singleTapRecognizer.require(toFail: doubleTapRecognizer)
            singleTapRecognizer.require(toFail: longPressRecognizer)
            singleTapRecognizer.require(toFail: panRecognizer)

            addGestureRecognizer(singleTapRecognizer)
            addGestureRecognizer(doubleTapRecognizer)
            addGestureRecognizer(threeFingerTapRecognizer)
            addGestureRecognizer(longPressRecognizer)
            addGestureRecognizer(panRecognizer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                hiddenVolumeView.setNeedsLayout()
                hiddenVolumeView.layoutIfNeeded()
            }
        }

        var currentScreen: UIScreen {
            window?.windowScene?.screen ?? UIScreen.main
        }

        private func findSlider(in view: UIView) -> UISlider? {
            for sub in view.subviews {
                if let slider = sub as? UISlider {
                    return slider
                }
                if let nested = findSlider(in: sub) {
                    return nested
                }
            }
            return nil
        }

        private func volumeSlider() -> UISlider? {
            if hiddenVolumeView.subviews.isEmpty {
                hiddenVolumeView.layoutIfNeeded()
            }
            return findSlider(in: hiddenVolumeView)
        }

        func currentVolumeFraction() -> Float {
            let avVol = AVAudioSession.sharedInstance().outputVolume
            if avVol.isFinite {
                cachedVolumeFraction = avVol
                return avVol
            }
            if let slider = volumeSlider() {
                let v = slider.value
                if v.isFinite {
                    cachedVolumeFraction = v
                    return v
                }
            }
            return cachedVolumeFraction
        }

        @discardableResult
        func setVolumeFraction(_ fraction: Float) -> Int {
            let clamped = min(max(fraction, 0.0), 1.0)
            cachedVolumeFraction = clamped
            if let slider = volumeSlider() {
                slider.setValue(clamped, animated: false)
                slider.sendActions(for: .valueChanged)
            }
            return Int((clamped * 100.0).rounded())
        }

        @objc private func handleSingleTap(_ gr: UITapGestureRecognizer) {
            guard gr.state == .ended else { return }
            coordinator?.handleSingleTap()
        }

        @objc private func handleDoubleTap(_ gr: UITapGestureRecognizer) {
            guard gr.state == .ended else { return }
            coordinator?.handleDoubleTap(at: gr.location(in: self), in: self)
        }

        @objc private func handleThreeFingerTap(_ gr: UITapGestureRecognizer) {
            guard gr.state == .ended else { return }
            coordinator?.handleThreeFingerTap()
        }

        @objc private func handleLongPress(_ gr: UILongPressGestureRecognizer) {
            coordinator?.handleLongPress(gr, in: self)
        }

        @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
            coordinator?.handlePan(gr, in: self)
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            let isLocked = coordinator?.parent.isLocked ?? false
            if isLocked {
                // 锁屏时仅允许单击显隐解锁按钮与三指诊断
                return gestureRecognizer === singleTapRecognizer || gestureRecognizer === threeFingerTapRecognizer
            }
            if gestureRecognizer === panRecognizer || gestureRecognizer === longPressRecognizer {
                if coordinator?.parent.isOverlayVisible == true {
                    let loc = gestureRecognizer.location(in: self)
                    if loc.y > bounds.height - 96 {
                        return false
                    }
                }
            }
            if gestureRecognizer === panRecognizer {
                if coordinator?.isLongPressActive == true {
                    return false
                }
            }
            if gestureRecognizer === longPressRecognizer {
                if coordinator?.isPanActive == true {
                    return false
                }
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }

    final class Coordinator {
        var parent: PlayerGestureOverlay

        private var downPos: CGPoint = .zero
        private var direction: PlayerGestureDirection = .none
        private var panActive: Bool = false
        private var longPressActive: Bool = false
        var isPanActive: Bool { panActive }
        var isLongPressActive: Bool { longPressActive }

        private var longPressAnchorX: CGFloat = 0
        private var startPosSec: Double = 0
        private var startDuration: Double = 0
        private var startBrightness: CGFloat = 0.5
        private var startVolume: Float = 0.5
        private var lastSeekDelta: Double = 0
        private var lastSeekTarget: Double = 0

        private let speedSession = PlaybackSpeedSession(initialBaseSpeed: 1.0)
        private let selectionFeedback = UISelectionFeedbackGenerator()

        init(parent: PlayerGestureOverlay) {
            self.parent = parent
            self.speedSession.setBaseSpeed(parent.baseSpeed)
        }

        func syncBaseSpeed(_ speed: Double) {
            speedSession.setBaseSpeed(speed)
        }

        func handleSingleTap() {
            if parent.isLocked {
                parent.onToggleUnlockButton()
            } else {
                parent.onSingleTap()
            }
        }

        func handleDoubleTap(at loc: CGPoint, in view: GestureSurfaceView) {
            guard !parent.isLocked else { return }
            let width = max(view.bounds.width, 1)
            if loc.x < width * 0.40 {
                parent.onDoubleTapLeft()
            } else if loc.x > width * 0.60 {
                parent.onDoubleTapRight()
            } else {
                parent.onDoubleTapCenter()
            }
        }

        func handleThreeFingerTap() {
            parent.onThreeFingerTap()
        }

        func handleLongPress(_ gr: UILongPressGestureRecognizer, in view: GestureSurfaceView) {
            guard !parent.isLocked else { return }
            let loc = gr.location(in: view)
            switch gr.state {
            case .began:
                longPressActive = true
                longPressAnchorX = loc.x
                let spd = speedSession.startLongPress(initialSpeed: parent.longPressInitialSpeed)
                selectionFeedback.prepare()
                selectionFeedback.selectionChanged()
                parent.onLongPressSpeedChange(spd, PlayerGestureMath.formatSpeedBadge(spd))

            case .changed:
                guard longPressActive else { return }
                let prevSpd = speedSession.activeSpeed
                let nextSpd = speedSession.updateLongPressDrag(
                    dxFromAnchor: loc.x - longPressAnchorX,
                    step: PlayerGestureMath.longPressStepPt
                )
                if abs(nextSpd - prevSpd) > 0.01 {
                    selectionFeedback.selectionChanged()
                    parent.onLongPressSpeedChange(nextSpd, PlayerGestureMath.formatSpeedBadge(nextSpd))
                }

            case .ended, .cancelled, .failed:
                guard longPressActive else { return }
                let restored = speedSession.endLongPress()
                longPressActive = false
                parent.onLongPressSpeedChange(restored, nil)

            default:
                break
            }
        }

        func handlePan(_ gr: UIPanGestureRecognizer, in view: GestureSurfaceView) {
            guard !parent.isLocked, !longPressActive else { return }
            let width = max(view.bounds.width, 1)
            let height = max(view.bounds.height, 1)

            switch gr.state {
            case .began:
                panActive = true
                let loc = gr.location(in: view)
                downPos = loc
                direction = .none
                lastSeekDelta = 0
                startPosSec = parent.currentPositionProvider()
                startDuration = parent.durationProvider()
                lastSeekTarget = startPosSec
                startBrightness = view.currentScreen.brightness
                startVolume = view.currentVolumeFraction()

            case .changed:
                guard panActive else { return }
                let translation = gr.translation(in: view)
                let dx = translation.x
                let dy = translation.y

                if direction == .none {
                    let detected = PlayerGestureMath.determineGestureDirection(
                        dx: dx,
                        dy: dy,
                        startX: downPos.x,
                        containerWidth: width,
                        threshold: PlayerGestureMath.gestureThresholdPt
                    )
                    if detected != .none {
                        direction = detected
                    } else {
                        return
                    }
                }

                switch direction {
                case .horizontalSeek:
                    guard startDuration > 0 else { return }
                    let rawDelta = PlayerGestureMath.calculateSeekDeltaSeconds(
                        dx: dx,
                        containerWidth: width,
                        durationSec: startDuration
                    )
                    let target = min(max(startPosSec + rawDelta, 0), startDuration)
                    let effectiveDelta = target - startPosSec
                    lastSeekDelta = effectiveDelta
                    lastSeekTarget = target
                    let primary = "\(TimeTicks.formatSeconds(Int64(target))) / \(TimeTicks.formatSeconds(Int64(startDuration)))"
                    let deltaText = PlayerGestureMath.isSeekCancelled(deltaSec: effectiveDelta)
                        ? "松手取消"
                        : PlayerGestureMath.formatSignedDelta(effectiveDelta)
                    parent.onSeekPreview(primary, deltaText)

                case .leftBrightness:
                    let deltaFrac = -dy / (height * PlayerGestureMath.verticalDragHeightFraction)
                    let nextB = min(max(startBrightness + deltaFrac, 0.0), 1.0)
                    view.currentScreen.brightness = nextB
                    let pct = Int((nextB * 100.0).rounded())
                    parent.onLevelHud("亮度 \(pct)%")

                case .rightVolume:
                    let deltaFrac = Float(-dy / (height * PlayerGestureMath.verticalDragHeightFraction))
                    let pct = view.setVolumeFraction(startVolume + deltaFrac)
                    parent.onLevelHud("音量 \(pct)%")

                case .none:
                    break
                }

            case .ended, .cancelled, .failed:
                guard panActive else { return }
                panActive = false
                let finishedDir = direction
                direction = .none
                if gr.state == .ended,
                   finishedDir == .horizontalSeek,
                   startDuration > 0,
                   !PlayerGestureMath.isSeekCancelled(deltaSec: lastSeekDelta) {
                    parent.onCommitSeek(lastSeekTarget)
                }
                parent.onSeekPreview(nil, nil)
                parent.onLevelHud(nil)

            default:
                break
            }
        }
    }
}
