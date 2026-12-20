import SwiftUI

/// iOS 样式水滴拉伸开关（1:1 照抄安卓 LgSwitch.kt：轨道 51×31pt，拇指 27pt，行进中段水滴形变）。
struct LgSwitch: View {
    @Binding var isOn: Bool
    var enabled: Bool = true

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @State private var stretchPhase: CGFloat = 0

    private let trackWidth: CGFloat = 51
    private let trackHeight: CGFloat = 31
    private let thumbSize: CGFloat = 27
    private let trackPadding: CGFloat = 2

    private var travel: CGFloat {
        trackWidth - thumbSize - trackPadding * 2
    }

    var body: some View {
        Button {
            guard enabled else { return }
            LgHaptics.perform(.toggle)
            if motionEnabled {
                withAnimation(.easeOut(duration: 0.08)) {
                    stretchPhase = 1
                }
                withAnimation(LgMotion.springSnappy) {
                    isOn.toggle()
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    withAnimation(LgMotion.springSnappy) {
                        stretchPhase = 0
                    }
                }
            } else {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(isOn ? LgColors.tint : LgColors.fill)
                    .frame(width: trackWidth, height: trackHeight)
                    .animation(motionEnabled ? LgMotion.fadeFast : nil, value: isOn)

                Circle()
                    .fill(LgColors.label)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: Color.black.opacity(0.28), radius: 2, x: 0, y: 1)
                    .scaleEffect(
                        x: motionEnabled ? (1.0 + stretchPhase * 0.24) : 1.0,
                        y: motionEnabled ? (1.0 - stretchPhase * 0.10) : 1.0
                    )
                    .offset(x: trackPadding + (isOn ? travel : 0))
                    .animation(motionEnabled ? LgMotion.springSnappy : nil, value: isOn)
            }
            .opacity(enabled ? 1.0 : 0.45)
            .frame(minWidth: trackWidth, minHeight: LgSpacing.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
    }
}
