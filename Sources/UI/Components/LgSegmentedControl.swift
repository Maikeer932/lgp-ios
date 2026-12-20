import SwiftUI

/// 分段控件纯选中逻辑（1:1 照抄安卓 LgSegmentedControl.kt）。
enum LgSegmentedLogic {
    static func clampIndex(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return -1 }
        return min(max(index, 0), count - 1)
    }

    static func resolveSelectionChange(currentIndex: Int, targetIndex: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let clampedCurrent = clampIndex(currentIndex, count: count)
        let clampedTarget = clampIndex(targetIndex, count: count)
        return clampedTarget != clampedCurrent ? clampedTarget : nil
    }
}

/// 分段控件（照抄安卓 LgSegmentedControl.kt：fill 底胶囊，bgElevated2 弹簧滑块）。
struct LgSegmentedControl: View {
    let options: [String]
    @Binding var selectedIndex: Int

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled

    var body: some View {
        if options.isEmpty {
            EmptyView()
        } else {
            let safeSelected = LgSegmentedLogic.clampIndex(selectedIndex, count: options.count)
            GeometryReader { proxy in
                let innerWidth = max(proxy.size.width - 6, 0)
                let segmentWidth = innerWidth / CGFloat(options.count)

                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.10))

                    if segmentWidth > 0 {
                        Capsule(style: .continuous)
                            .fill(Color.white.opacity(0.20))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75))
                            .frame(width: segmentWidth, height: 38)
                            .offset(x: 3 + CGFloat(safeSelected) * segmentWidth)
                            .animation(motionEnabled ? LgMotion.springSnappy : nil, value: safeSelected)
                    }

                    HStack(spacing: 0) {
                        ForEach(Array(options.enumerated()), id: \.offset) { index, label in
                            let isSelected = (index == safeSelected)
                            Button {
                                if let next = LgSegmentedLogic.resolveSelectionChange(
                                    currentIndex: safeSelected,
                                    targetIndex: index,
                                    count: options.count
                                ) {
                                    LgHaptics.perform(.tick)
                                    selectedIndex = next
                                }
                            } label: {
                                Text(label)
                                    .lgTextStyle(LgType.footnote.withWeight(isSelected ? .semibold : .regular))
                                    .foregroundColor(isSelected ? LgColors.label : LgColors.label2)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .padding(.horizontal, LgSpacing.s8)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(3)
                }
            }
            .frame(height: LgSpacing.minTouchTarget)
        }
    }
}
