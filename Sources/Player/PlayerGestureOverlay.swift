import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

/// R2：统一播放页手势层（1:1 复刻安卓 `PlayerActivity.kt:1515-1780` + `PlayerGestureMath.kt`）。
/// 单一 UIView 状态机精确处理：单击显隐、280ms 双击左/中/右、400ms 长按倍速及左右拖切档(1.5/2/3x)、
/// 横向拖动预览+松手 seek、左半屏亮度、右半屏音量（隐藏 MPVolumeView UISlider）、锁屏屏蔽。
struct PlayerGestureOverlay: UIViewRepresentable {
    var isLocked: Bool
    var currentPositionProvider: () -> Double
    var durationProvider: () -> Double
    var longPressInitialSpeed: Double

    var onSingleTap: () -> Void
    var onToggleUnlockButton: () -> Void
    var onDoubleTapLeft: () -> Void
    var onDoubleTapRight: () -> Void
    var onDoubleTapCenter: () -> Void
    var onLongPressSpeedChange: (_ speed: Double?, _ badgeText: String?) -> Void
    var onSeekPreview: (_ primary: String?, _ delta: String?) -> Void
    var onCommitSeek: (_ targetSec: Double) -> Void
    var onLevelHud: (_ text: String?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> GestureSurfaceView {
        let view = GestureSurfaceView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        view.isAccessibilityElement = false
        view.accessibilityIdentifier = "player_gesture_layer"
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ uiView: GestureSurfaceView, context: Context) {
        context.coordinator.parent = self
        uiView.coordinator = context.coordinator
    }

    final class GestureSurfaceView: UIView, UIGestureRecognizerDelegate {
        weak var coordinator: Coordinator?

        // iOS 16+ 要求 MPVolumeView 处于窗口内且 alpha >= 0.01 才会真正激活内部 MPVolumeSlider（alpha=0.001 或 (-2000,-2000) 在 iOS 16 会失效）
        private let volumeContainer: UIView = {
            let c = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            c.clipsToBounds = true
            c.alpha = 0.01
            c.isUserInteractionEnabled = false
            return c
        }()

        private let hiddenVolumeView: MPVolumeView = {
            let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 120, height: 40))
            v.showsVolumeSlider = true
            v.isUserInteractionEnabled = false
            return v
        }()

        private var cachedVolumeFraction: Float = 0.5
        private lazy var panRecognizer: UIPanGestureRecognizer = {
            let p = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            p.minimumNumberOfTouches = 1
            p.maximumNumberOfTouches = 1
            p.cancelsTouchesInView = true
            p.delegate = self
            return p
        }()

        override init(frame: CGRect) {
            super.init(frame: frame)
            volumeContainer.addSubview(hiddenVolumeView)
            addSubview(volumeContainer)
            addGestureRecognizer(panRecognizer)
            hiddenVolumeView.layoutIfNeeded()
            cachedVolumeFraction = AVAudioSession.sharedInstance().outputVolume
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

        private func volumeSlider() -> UISlider? {
            if hiddenVolumeView.subviews.isEmpty {
                hiddenVolumeView.layoutIfNeeded()
            }
            for sub in hiddenVolumeView.subviews {
                if let slider = sub as? UISlider {
                    return slider
                }
            }
            return nil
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

        @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
            coordinator?.handlePan(gr, in: self)
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === panRecognizer {
                if coordinator?.isLongPressActive == true {
                    return false
                }
                if coordinator?.parent.isLocked == true {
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

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            if (event?.allTouches?.count ?? touches.count) >= 3 {
                coordinator?.cancelActiveGesture()
                return
            }
            guard let touch = touches.first else { return }
            coordinator?.handleTouchesBegan(touch, in: self)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            if (event?.allTouches?.count ?? touches.count) >= 3 {
                coordinator?.cancelActiveGesture()
                return
            }
            guard let touch = touches.first else { return }
            coordinator?.handleTouchesMoved(touch, in: self)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = touches.first else { return }
            coordinator?.handleTouchesEnded(touch, in: self)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            coordinator?.cancelActiveGesture()
        }
    }

    final class Coordinator {
        var parent: PlayerGestureOverlay

        private var activeTouch: UITouch? = nil
        private var downPos: CGPoint = .zero
        private var lastPos: CGPoint = .zero
        private var lockedMoved: Bool = false
        private var direction: PlayerGestureDirection = .none
        private var panActive: Bool = false
        private var longPressActive: Bool = false
        var isLongPressActive: Bool { longPressActive }
        private var longPressAnchorX: CGFloat = 0
        private var startPosSec: Double = 0
        private var startDuration: Double = 0
        private var startBrightness: CGFloat = 0.5
        private var startVolume: Float = 0.5
        private var lastSeekDelta: Double = 0
        private var lastSeekTarget: Double = 0

        private var lastTapTime: TimeInterval = 0
        private var lastTapX: CGFloat = 0
        private var pendingSingleTapWork: DispatchWorkItem? = nil
        private var longPressWork: DispatchWorkItem? = nil
        private let speedSession = PlaybackSpeedSession(initialBaseSpeed: 1.0)
        private let selectionFeedback = UISelectionFeedbackGenerator()

        init(parent: PlayerGestureOverlay) {
            self.parent = parent
        }

        func handleTouchesBegan(_ touch: UITouch, in view: GestureSurfaceView) {
            guard activeTouch == nil else { return }
            activeTouch = touch
            let pos = touch.location(in: view)
            downPos = pos
            lastPos = pos
            lockedMoved = false
            direction = .none
            longPressActive = false
            longPressAnchorX = pos.x
            lastSeekDelta = 0
            startPosSec = parent.currentPositionProvider()
            startDuration = parent.durationProvider()
            lastSeekTarget = startPosSec
            startBrightness = view.currentScreen.brightness
            startVolume = view.currentVolumeFraction()

            longPressWork?.cancel()
            longPressWork = nil

            guard !parent.isLocked else { return }

            let work = DispatchWorkItem { [weak self] in
                guard let self, self.activeTouch != nil, self.direction == .none, !self.longPressActive, !self.parent.isLocked else {
                    return
                }
                self.longPressActive = true
                self.longPressAnchorX = self.lastPos.x
                self.pendingSingleTapWork?.cancel()
                self.pendingSingleTapWork = nil
                let spd = self.speedSession.startLongPress(initialSpeed: self.parent.longPressInitialSpeed)
                self.selectionFeedback.prepare()
                self.selectionFeedback.selectionChanged()
                self.parent.onLongPressSpeedChange(spd, PlayerGestureMath.formatSpeedBadge(spd))
            }
            longPressWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + PlayerGestureMath.longPressTimeoutSec, execute: work)
        }

        func handleTouchesMoved(_ touch: UITouch, in view: GestureSurfaceView) {
            guard touch === activeTouch else { return }
            let pos = touch.location(in: view)
            lastPos = pos
            let dx = pos.x - downPos.x
            let dy = pos.y - downPos.y
            let width = max(view.bounds.width, 1)
            let height = max(view.bounds.height, 1)

            if parent.isLocked {
                if abs(dx) >= PlayerGestureMath.gestureThresholdPt || abs(dy) >= PlayerGestureMath.gestureThresholdPt {
                    lockedMoved = true
                }
                return
            }

            if longPressActive {
                let prevSpd = speedSession.activeSpeed
                let nextSpd = speedSession.updateLongPressDrag(
                    dxFromAnchor: pos.x - longPressAnchorX,
                    step: PlayerGestureMath.longPressStepPt
                )
                if abs(nextSpd - prevSpd) > 0.01 {
                    selectionFeedback.selectionChanged()
                    parent.onLongPressSpeedChange(nextSpd, PlayerGestureMath.formatSpeedBadge(nextSpd))
                }
                return
            }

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
                    longPressWork?.cancel()
                    longPressWork = nil
                    pendingSingleTapWork?.cancel()
                    pendingSingleTapWork = nil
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
        }

        /// 使用原生 UIPanGestureRecognizer 处理横拖进度/左滑亮度/右滑音量，避免 iOS 16 UIHostingController 截断原始 touchesMoved。
        func handlePan(_ gr: UIPanGestureRecognizer, in view: GestureSurfaceView) {
            guard !parent.isLocked, !longPressActive else { return }
            let width = max(view.bounds.width, 1)
            let height = max(view.bounds.height, 1)

            switch gr.state {
            case .began:
                panActive = true
                activeTouch = nil
                longPressWork?.cancel()
                longPressWork = nil
                pendingSingleTapWork?.cancel()
                pendingSingleTapWork = nil
                let loc = gr.location(in: view)
                downPos = loc
                lastPos = loc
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

        func handleTouchesEnded(_ touch: UITouch, in view: GestureSurfaceView) {
            guard touch === activeTouch else { return }
            activeTouch = nil
            longPressWork?.cancel()
            longPressWork = nil

            let width = max(view.bounds.width, 1)

            if parent.isLocked {
                if !lockedMoved {
                    parent.onToggleUnlockButton()
                }
                return
            }

            if longPressActive {
                let restored = speedSession.endLongPress()
                longPressActive = false
                parent.onLongPressSpeedChange(restored, nil)
                return
            }

            if direction != .none {
                let finishedDir = direction
                direction = .none
                if finishedDir == .horizontalSeek,
                   startDuration > 0,
                   !PlayerGestureMath.isSeekCancelled(deltaSec: lastSeekDelta) {
                    parent.onCommitSeek(lastSeekTarget)
                }
                parent.onSeekPreview(nil, nil)
                parent.onLevelHud(nil)
                return
            }

            // 单击 vs 双击（280ms 窗口 + 同侧 25% 宽度内）
            let now = ProcessInfo.processInfo.systemUptime
            let isDoubleTap = (now - lastTapTime) <= PlayerGestureMath.doubleTapWindowSec
                && abs(downPos.x - lastTapX) < width * 0.25

            if isDoubleTap {
                pendingSingleTapWork?.cancel()
                pendingSingleTapWork = nil
                lastTapTime = 0
                if downPos.x < width * 0.45 {
                    parent.onDoubleTapLeft()
                } else if downPos.x > width * 0.55 {
                    parent.onDoubleTapRight()
                } else {
                    parent.onDoubleTapCenter()
                }
            } else {
                lastTapTime = now
                lastTapX = downPos.x
                pendingSingleTapWork?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    self?.parent.onSingleTap()
                }
                pendingSingleTapWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + PlayerGestureMath.singleTapDelaySec, execute: work)
            }
        }

        func cancelActiveGesture() {
            // 如果是因为 panRecognizer 接管导致的 touchesCancelled，不要清掉正在进行的 pan 状态
            if panActive {
                activeTouch = nil
                longPressWork?.cancel()
                longPressWork = nil
                return
            }
            activeTouch = nil
            longPressWork?.cancel()
            longPressWork = nil
            if longPressActive {
                let restored = speedSession.endLongPress()
                longPressActive = false
                parent.onLongPressSpeedChange(restored, nil)
            }
            direction = .none
            parent.onSeekPreview(nil, nil)
            parent.onLevelHud(nil)
        }
    }
}
