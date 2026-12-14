import SwiftUI
import UIKit

/// 0.5.0 全局液态玻璃按钮默认值与纯数学计算（1:1 照抄安卓 LgLiquidGlassButton.kt）。
enum LgLiquidGlassStyle {
    case glass
    case transparent
}

enum LgLiquidGlassDefaults {
    static let interactionScale: CGFloat = 1.05
    static let stretch: CGFloat = 0.5
    static let resistance: CGFloat = 0.08
    static let glowColor: Color = Color.white.opacity(0.24)
    static let clearFill: Color = Color.white.opacity(0.08)
    static let prominentFill: Color = Color.white.opacity(0.16)
    static let darkFill: Color = Color.black.opacity(0.26)
}

struct LgLiquidStretchTransform: Equatable {
    let scaleX: CGFloat
    let scaleY: CGFloat
    let offsetX: CGFloat
    let offsetY: CGFloat
}

enum LgLiquidGlassMath {
    /// 阻尼跟手公式：stretch * v / (1 + resistance * abs(v) / 4)
    static func rubber(
        _ value: CGFloat,
        stretch: CGFloat = LgLiquidGlassDefaults.stretch,
        resistance: CGFloat = LgLiquidGlassDefaults.resistance
    ) -> CGFloat {
        stretch * value / (1.0 + resistance * abs(value) / 4.0)
    }

    /// 按下放大 + 拖动沿轴拉伸/反向收窄
    static func stretchTransform(
        press: CGFloat,
        drag: CGSize,
        size: CGSize,
        interactionScale: CGFloat = LgLiquidGlassDefaults.interactionScale,
        motionEnabled: Bool = true
    ) -> LgLiquidStretchTransform {
        guard motionEnabled else {
            return LgLiquidStretchTransform(scaleX: 1, scaleY: 1, offsetX: 0, offsetY: 0)
        }
        let base = 1.0 + (interactionScale - 1.0) * press
        let w = max(size.width, 1.0)
        let h = max(size.height, 1.0)
        let ax = abs(drag.width) / w
        let ay = abs(drag.height) / h
        let sx = min(max(base * (1.0 + ax * 0.9 - ay * 0.35), 0.85), 1.30)
        let sy = min(max(base * (1.0 + ay * 0.9 - ax * 0.35), 0.85), 1.30)
        return LgLiquidStretchTransform(
            scaleX: sx,
            scaleY: sy,
            offsetX: drag.width * 0.6,
            offsetY: drag.height * 0.6
        )
    }
}

/// 不拦截 ScrollView 滚动的触摸透传监听器（对应安卓 PointerEventPass.Final）。
private struct LgPassthroughTouchObserver: UIViewRepresentable {
    let enabled: Bool
    let onBegan: (CGPoint) -> Void
    let onMoved: (CGPoint) -> Void
    let onEnded: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onBegan: onBegan, onMoved: onMoved, onEnded: onEnded)
    }

    func makeUIView(context: Context) -> TouchObserverView {
        let view = TouchObserverView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = enabled
        let recognizer = PassthroughTouchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTouch(_:)))
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = context.coordinator
        view.addGestureRecognizer(recognizer)
        context.coordinator.recognizer = recognizer
        return view
    }

    func updateUIView(_ uiView: TouchObserverView, context: Context) {
        uiView.isUserInteractionEnabled = enabled
        context.coordinator.onBegan = onBegan
        context.coordinator.onMoved = onMoved
        context.coordinator.onEnded = onEnded
        context.coordinator.recognizer?.isEnabled = enabled
    }

    final class TouchObserverView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard isUserInteractionEnabled, bounds.contains(point) else { return nil }
            return self
        }
    }

    final class PassthroughTouchGestureRecognizer: UIGestureRecognizer {
        private var trackedTouch: UITouch?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesBegan(touches, with: event)
            guard trackedTouch == nil, let touch = touches.first else { return }
            trackedTouch = touch
            state = .began
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesMoved(touches, with: event)
            guard let trackedTouch, touches.contains(trackedTouch) else { return }
            state = .changed
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesEnded(touches, with: event)
            guard let trackedTouch, touches.contains(trackedTouch) else { return }
            self.trackedTouch = nil
            state = .ended
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesCancelled(touches, with: event)
            guard let trackedTouch, touches.contains(trackedTouch) else { return }
            self.trackedTouch = nil
            state = .cancelled
        }

        override func reset() {
            super.reset()
            trackedTouch = nil
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onBegan: (CGPoint) -> Void
        var onMoved: (CGPoint) -> Void
        var onEnded: (Bool) -> Void
        weak var recognizer: PassthroughTouchGestureRecognizer?
        private var beganWindowPoint: CGPoint? = nil
        private var cancelledByScrollOrDrag: Bool = false

        init(
            onBegan: @escaping (CGPoint) -> Void,
            onMoved: @escaping (CGPoint) -> Void,
            onEnded: @escaping (Bool) -> Void
        ) {
            self.onBegan = onBegan
            self.onMoved = onMoved
            self.onEnded = onEnded
        }

        private func isAncestorScrollViewActive(_ view: UIView) -> Bool {
            var cur = view.superview
            while let sv = cur {
                if let scroll = sv as? UIScrollView, scroll.isDragging || scroll.isDecelerating {
                    return true
                }
                cur = sv.superview
            }
            return false
        }

        @objc func handleTouch(_ gesture: PassthroughTouchGestureRecognizer) {
            guard let view = gesture.view else { return }
            let loc = gesture.location(in: view)
            let windowLoc = gesture.location(in: nil)
            switch gesture.state {
            case .began:
                beganWindowPoint = windowLoc
                cancelledByScrollOrDrag = isAncestorScrollViewActive(view)
                if !cancelledByScrollOrDrag {
                    onBegan(loc)
                }
            case .changed:
                if !cancelledByScrollOrDrag {
                    let movedDist: CGFloat = {
                        guard let start = beganWindowPoint else { return 0 }
                        return hypot(windowLoc.x - start.x, windowLoc.y - start.y)
                    }()
                    if movedDist > 10.0 || isAncestorScrollViewActive(view) {
                        cancelledByScrollOrDrag = true
                        onEnded(false)
                    } else {
                        onMoved(loc)
                    }
                }
            case .ended:
                let shouldTrigger: Bool
                if cancelledByScrollOrDrag || isAncestorScrollViewActive(view) {
                    shouldTrigger = false
                } else {
                    let movedDist: CGFloat = {
                        guard let start = beganWindowPoint else { return 0 }
                        return hypot(windowLoc.x - start.x, windowLoc.y - start.y)
                    }()
                    let inside = view.bounds.insetBy(dx: -8, dy: -8).contains(loc)
                    shouldTrigger = inside && movedDist <= 10.0
                }
                beganWindowPoint = nil
                cancelledByScrollOrDrag = false
                onEnded(shouldTrigger)
            case .cancelled, .failed:
                beganWindowPoint = nil
                cancelledByScrollOrDrag = false
                onEnded(false)
            default:
                break
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

/// 液态玻璃按钮修饰符（§3.6）：
/// 1. 填充 + 可选 .ultraThinMaterial（播放页传 useMaterial: false）
/// 2. 120° 方向光描边（1.2pt AngularGradient）
/// 3. 菲涅尔内辉（7pt 3.5% + 3pt 5%）
/// 4. 触点径向辉光（50ms 亮起，跟手移动，松手 260ms 淡出 + 整体白 7%）
/// 5. 按下放大 1.05 + 拖动阻尼拉伸 + 松手弹簧回弹
struct LgLiquidGlassButtonModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let fillColor: Color
    let rimIntensity: CGFloat
    let style: LgLiquidGlassStyle
    let useMaterial: Bool
    let enabled: Bool
    let interactionScale: CGFloat
    let stretch: CGFloat
    let resistance: CGFloat
    let glowColor: Color
    let glowRadius: CGFloat
    let action: () -> Void

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @State private var pressProgress: CGFloat = 0
    @State private var glowProgress: CGFloat = 0
    @State private var touchOrigin: CGPoint?
    @State private var touchLocation: CGPoint?
    @State private var dragOffset: CGSize = .zero
    @State private var viewSize: CGSize = .zero

    private var clampedRim: Double {
        Double(min(max(rimIntensity, 0), 2))
    }

    private var rimGradient: AngularGradient {
        let amb = Color.white.opacity(min(0.16 * clampedRim, 1.0))
        let kick = Color.white.opacity(min(0.42 * clampedRim, 1.0))
        let key = Color.white.opacity(min(0.95 * clampedRim, 1.0))
        return AngularGradient(
            gradient: Gradient(stops: [
                .init(color: amb, location: 0.00),
                .init(color: amb, location: 0.08),
                .init(color: kick, location: 0.167),
                .init(color: amb, location: 0.25),
                .init(color: amb, location: 0.53),
                .init(color: key, location: 0.667),
                .init(color: amb, location: 0.80),
                .init(color: amb, location: 1.00),
            ]),
            center: .center,
            angle: .degrees(0)
        )
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            nativeGlassBody(content: content)
        } else {
            legacyGlassBody(content: content)
        }
    }

    @available(iOS 26.0, *)
    private func nativeGlassBody(content: Content) -> some View {
        let drawGlass = (style == .glass)
        let hasColorTint = drawGlass && fillColor != LgLiquidGlassDefaults.clearFill && fillColor != LgLiquidGlassDefaults.darkFill
        return content
            .contentShape(shape)
            .modifier(
                LgConditionalNativeGlass(
                    enabled: drawGlass,
                    shape: shape,
                    tint: hasColorTint ? fillColor : nil,
                    interactive: enabled
                )
            )
            .overlay {
                LgPassthroughTouchObserver(
                    enabled: enabled,
                    onBegan: { _ in },
                    onMoved: { _ in },
                    onEnded: { shouldTrigger in
                        if shouldTrigger && enabled {
                            action()
                        }
                    }
                )
            }
            .opacity(enabled ? 1.0 : 0.5)
            .accessibilityAddTraits(.isButton)
    }

    private func legacyGlassBody(content: Content) -> some View {
        let transform = LgLiquidGlassMath.stretchTransform(
            press: pressProgress,
            drag: dragOffset,
            size: viewSize,
            interactionScale: interactionScale,
            motionEnabled: motionEnabled && enabled
        )
        let drawGlass = (style == .glass)

        return content
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { viewSize = proxy.size }
                        .onChange(of: proxy.size) { newSize in viewSize = newSize }
                }
            }
            .background {
                if drawGlass {
                    Color.clear
                        .lgNativeGlass(
                            in: shape,
                            tint: nil,
                            interactive: false,
                            fallbackFill: fillColor,
                            fallbackBorder: Color.clear,
                            fallbackUseMaterial: useMaterial
                        )
                        .overlay {
                            ZStack {
                                if glowProgress > 0 {
                                    shape.fill(Color.white.opacity(0.07 * Double(glowProgress)))
                                }
                                if clampedRim > 0 {
                                    shape.stroke(Color.white.opacity(0.035 * clampedRim), lineWidth: 7)
                                    shape.stroke(Color.white.opacity(0.05 * clampedRim), lineWidth: 3)
                                }
                            }
                        }
                }
            }
            .overlay {
                if glowProgress > 0 && enabled {
                    let centerPoint = touchLocation ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
                    let radius = max(max(viewSize.width, viewSize.height) * 0.75 * glowRadius, 1)
                    let unitCenter = UnitPoint(
                        x: viewSize.width > 0 ? centerPoint.x / viewSize.width : 0.5,
                        y: viewSize.height > 0 ? centerPoint.y / viewSize.height : 0.5
                    )
                    shape.fill(
                        RadialGradient(
                            colors: [glowColor.opacity(Double(glowProgress)), .clear],
                            center: unitCenter,
                            startRadius: 0,
                            endRadius: radius
                        )
                    )
                    .allowsHitTesting(false)
                }
            }
            .overlay {
                if drawGlass && clampedRim > 0 {
                    shape
                        .strokeBorder(rimGradient, lineWidth: 1.2)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(shape)
            .overlay {
                LgPassthroughTouchObserver(
                    enabled: enabled,
                    onBegan: { loc in
                        touchOrigin = loc
                        touchLocation = loc
                        withAnimation(.linear(duration: 0.05)) {
                            glowProgress = 1
                        }
                        withAnimation(motionEnabled ? .interpolatingSpring(stiffness: 700, damping: 2 * 0.6 * sqrt(700)) : .easeOut(duration: 0.08)) {
                            pressProgress = 1
                        }
                    },
                    onMoved: { loc in
                        touchLocation = loc
                        if motionEnabled, let origin = touchOrigin {
                            let dx = loc.x - origin.x
                            let dy = loc.y - origin.y
                            dragOffset = CGSize(
                                width: LgLiquidGlassMath.rubber(dx, stretch: stretch, resistance: resistance),
                                height: LgLiquidGlassMath.rubber(dy, stretch: stretch, resistance: resistance)
                            )
                        }
                    },
                    onEnded: { shouldTrigger in
                        withAnimation(
                            motionEnabled
                                ? .interpolatingSpring(mass: 1, stiffness: 420, damping: 2 * 0.55 * sqrt(420))
                                : .easeOut(duration: 0.12)
                        ) {
                            pressProgress = 0
                        }
                        withAnimation(
                            motionEnabled
                                ? .interpolatingSpring(mass: 1, stiffness: 400, damping: 2 * 0.5 * sqrt(400))
                                : .easeOut(duration: 0.12)
                        ) {
                            dragOffset = .zero
                        }
                        withAnimation(.easeInOut(duration: 0.26)) {
                            glowProgress = 0
                        }
                        touchOrigin = nil
                        if shouldTrigger && enabled {
                            action()
                        }
                    }
                )
            }
            .scaleEffect(x: transform.scaleX, y: transform.scaleY)
            .offset(x: transform.offsetX, y: transform.offsetY)
            .opacity(enabled ? 1.0 : 0.5)
            .accessibilityAddTraits(.isButton)
    }
}

@available(iOS 26.0, *)
private struct LgConditionalNativeGlass<S: InsettableShape>: ViewModifier {
    let enabled: Bool
    let shape: S
    let tint: Color?
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.lgNativeGlass(in: shape, tint: tint, interactive: interactive)
        } else {
            content
        }
    }
}

extension View {
    func lgLiquidGlassButton<S: InsettableShape>(
        shape: S = Capsule(style: .continuous),
        fill: Color = LgLiquidGlassDefaults.clearFill,
        rim: CGFloat = 1.0,
        style: LgLiquidGlassStyle = .glass,
        useMaterial: Bool = false,
        enabled: Bool = true,
        interactionScale: CGFloat = LgLiquidGlassDefaults.interactionScale,
        stretch: CGFloat = LgLiquidGlassDefaults.stretch,
        resistance: CGFloat = LgLiquidGlassDefaults.resistance,
        glowColor: Color = LgLiquidGlassDefaults.glowColor,
        glowRadius: CGFloat = 1.0,
        action: @escaping () -> Void
    ) -> some View {
        modifier(
            LgLiquidGlassButtonModifier(
                shape: shape,
                fillColor: fill,
                rimIntensity: rim,
                style: style,
                useMaterial: useMaterial,
                enabled: enabled,
                interactionScale: interactionScale,
                stretch: stretch,
                resistance: resistance,
                glowColor: glowColor,
                glowRadius: glowRadius,
                action: action
            )
        )
    }
}
