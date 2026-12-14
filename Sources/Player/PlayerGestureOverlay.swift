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

    final class GestureSurfaceView: UIView {
        weak var coordinator: Coordinator?

        private let hiddenVolumeView: MPVolumeView = {
            let v = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 120, height: 40))
            v.alpha = 0.001
            v.isUserInteractionEnabled = false
            return v
        }()

        private var cachedVolumeFraction: Float = 0.5

        override init(frame: CGRect) {
            super.init(frame: frame)
            addSubview(hiddenVolumeView)
            cachedVolumeFraction = AVAudioSession.sharedInstance().outputVolume
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        private func volumeSlider() -> UISlider? {
            for sub in hiddenVolumeView.subviews {
                if let slider = sub as? UISlider {
                    return slider
                }
            }
            return nil
        }

        func currentVolumeFraction() -> Float {
            if let slider = volumeSlider() {
                let v = slider.value
                if v.isFinite {
                    cachedVolumeFraction = v
                    return v
                }
            }
            let avVol = AVAudioSession.sharedInstance().outputVolume
            if avVol.isFinite {
                cachedVolumeFraction = avVol
                return avVol
            }
            return cachedVolumeFraction
        }

        @discardableResult
        func setVolumeFraction(_ fraction: Float) -> Int {
            let clamped = min(max(fraction, 0.0), 1.0)
            cachedVolumeFraction = clamped
            if let slider = volumeSlider() {
                slider.value = clamped
                slider.sendActions(for: .valueChanged)
            }
            return Int((clamped * 100.0).rounded())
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
        private var longPressActive: Bool = false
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
            startBrightness = UIScreen.main.brightness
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
                UIScreen.main.brightness = nextB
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
