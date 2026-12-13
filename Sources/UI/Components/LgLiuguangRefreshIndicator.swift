import SwiftUI

/// 流光下拉刷新指示条（1:1 照抄安卓 LgLiuguangRefreshIndicator.kt）。
struct LgLiuguangRefreshIndicator: View {
    let pullProgress: CGFloat
    let isRefreshing: Bool
    var isVisible: Bool = true
    var barHeight: CGFloat = 3

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @State private var sweepPhase: CGFloat = 0.5
    @State private var hapticFired = false

    private var clampedPull: CGFloat {
        min(max(pullProgress, 0), 1)
    }

    private var visibilityAlpha: Double {
        if isRefreshing { return 1.0 }
        if clampedPull <= 0.01 { return 0.0 }
        return Double(min(max(0.25 + clampedPull * 0.75, 0), 1))
    }

    var body: some View {
        Canvas { context, size in
            guard visibilityAlpha > 0, size.width > 0, size.height > 0 else { return }
            let bandWidth = isRefreshing
                ? size.width * 0.65
                : size.width * (0.25 + clampedPull * 0.75)
            let startX = isRefreshing
                ? (sweepPhase * (size.width + bandWidth)) - bandWidth
                : (size.width - bandWidth) * 0.5

            let gradient = Gradient(colors: [
                .clear,
                LgColors.liuguangStart.opacity(visibilityAlpha),
                LgColors.liuguangMid.opacity(visibilityAlpha),
                LgColors.liuguangEnd.opacity(visibilityAlpha),
                .clear,
            ])
            let rect = CGRect(origin: .zero, size: size)
            let path = Path(roundedRect: rect, cornerRadius: size.height * 0.5)
            context.fill(
                path,
                with: .linearGradient(
                    gradient,
                    startPoint: CGPoint(x: startX, y: 0),
                    endPoint: CGPoint(x: startX + bandWidth, y: 0)
                )
            )
        }
        .frame(maxWidth: .infinity)
        .frame(height: barHeight)
        .onChange(of: clampedPull) { value in
            if value >= 1.0 && !hapticFired && !isRefreshing {
                hapticFired = true
                LgHaptics.perform(.refreshTrigger)
            } else if value < 0.2 && !isRefreshing {
                hapticFired = false
            }
        }
        .onAppear { startSweepIfNeeded() }
        .onChange(of: isRefreshing) { _ in startSweepIfNeeded() }
    }

    private func startSweepIfNeeded() {
        if isRefreshing && isVisible && motionEnabled {
            sweepPhase = 0
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
                sweepPhase = 1
            }
        } else {
            sweepPhase = 0.5
        }
    }
}
