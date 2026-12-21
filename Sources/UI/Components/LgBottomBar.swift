import SwiftUI
import UIKit

enum LgBottomBarMetrics {
    static var safeAreaBottom: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let keyWindow = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow }) ?? scenes.first?.windows.first
        return keyWindow?.safeAreaInsets.bottom ?? 0
    }

    /// 导航栏离屏幕最底边的距离（全面屏安全区 34pt 下为 20pt，刚好在底部白条上方一点；Home 键机型 14pt）。
    static var barBottomDistance: CGFloat {
        let safe = safeAreaBottom
        return safe > 0 ? max(safe - 14, 18) : 14
    }

    /// 首页底部滚动留白：导航栏高 60 + 离底距离 + 16。
    static var homeContentBottomPadding: CGFloat {
        60 + barBottomDistance + 16
    }
}

struct LgBottomBarItem: Identifiable, Equatable {
    let id: String
    let label: String
    let outlineSystemName: String
    let filledSystemName: String
}

/// 底部悬浮液态玻璃胶囊导航栏（1:1 照抄安卓 LgBottomBar.kt & §4.1）：
/// - 底部 130pt 渐暗
/// - 60pt 高圆角 30 玻璃胶囊 + 独立水滴指示器（弹簧滑动 + 横向拖动跟手拉伸）
/// - 右侧独立 60×60 搜索玻璃圆钮
struct LgBottomBar: View {
    let items: [LgBottomBarItem]
    let selectedId: String
    var warmTint: Bool = false
    var onSelect: (LgBottomBarItem) -> Void
    var onSearchClick: (() -> Void)? = nil

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @State private var isDragging = false
    @State private var dragFraction: CGFloat = 0
    @State private var bounceTabId: String? = nil

    private var selectedIndex: Int {
        max(0, items.firstIndex(where: { $0.id == selectedId }) ?? 0)
    }

    var body: some View {
        if items.isEmpty {
            EmptyView()
        } else {
            let scrimBase = warmTint ? LgColors.navScrimWarm : LgColors.navScrimCool
            let safeBottom = LgBottomBarMetrics.safeAreaBottom
            let barBottom = LgBottomBarMetrics.barBottomDistance
            ZStack(alignment: .bottom) {
                // 通透透明渐变，延伸到屏幕最底部（无硬边黑影块）
                LinearGradient(
                    stops: [
                        .init(color: scrimBase.opacity(0.0), location: 0.0),
                        .init(color: scrimBase.opacity(0.45), location: 0.62),
                        .init(color: scrimBase.opacity(0.82), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 130 + safeBottom)
                .allowsHitTesting(false)

                LgGlassContainer(spacing: 12) {
                    HStack(spacing: 12) {
                        pillBar
                        if let onSearchClick {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 22, weight: .regular))
                                .foregroundColor(.white)
                                .frame(width: 60, height: 60)
                                .lgLiquidGlassButton(
                                    shape: Circle(),
                                    fill: Color.white.opacity(0.13),
                                    rim: 1.1,
                                    useMaterial: true,
                                    action: onSearchClick
                                )
                        }
                    }
                }
                .background {
                    Color.clear
                        .allowsHitTesting(false)
                        .accessibilityElement()
                        .accessibilityIdentifier("lg_bottom_bar_pill")
                }
                .padding(.horizontal, onSearchClick != nil ? 18 : 32)
                .padding(.bottom, barBottom)
            }
            .frame(maxWidth: .infinity)
            .ignoresSafeArea(edges: .bottom)
        }
    }

    private var pillBar: some View {
        let effectivePos = isDragging ? dragFraction : CGFloat(selectedIndex)
        let targetDelta = min(abs(CGFloat(selectedIndex) - effectivePos), 1.0)
        let dropletScaleX: CGFloat = motionEnabled ? (isDragging ? 1.08 : (targetDelta > 0.02 ? 1.0 + targetDelta * 0.24 : 1.0)) : 1.0
        let dropletScaleY: CGFloat = motionEnabled ? (isDragging ? 1.06 : (targetDelta > 0.02 ? 1.0 - targetDelta * 0.12 : 1.0)) : 1.0

        return GeometryReader { proxy in
            let innerWidth = max(proxy.size.width - 12, 0)
            let tabWidth = innerWidth / CGFloat(max(items.count, 1))

            ZStack(alignment: .leading) {
                // 独立水滴指示器（iOS 26+ 使用原生液态玻璃）
                if tabWidth > 0 {
                    Color.clear
                        .frame(width: tabWidth, height: 50)
                        .lgNativeGlass(
                            in: RoundedRectangle(cornerRadius: 25, style: .continuous),
                            tint: Color.white.opacity(0.12),
                            interactive: true,
                            fallbackFill: LgColors.glassFillActive,
                            fallbackBorder: Color.clear,
                            fallbackUseMaterial: false
                        )
                        .scaleEffect(x: dropletScaleX, y: dropletScaleY)
                        .offset(x: 6 + effectivePos * tabWidth)
                        .animation(motionEnabled && !isDragging ? LgMotion.springBouncy : nil, value: selectedIndex)
                }

                HStack(spacing: 2) {
                    ForEach(items) { item in
                        let selected = item.id == selectedId
                        tabButton(item: item, selected: selected)
                            .accessibilityIdentifier("bottom_tab_\(item.id)")
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard tabWidth > 0 else { return }
                        isDragging = true
                        let raw = ((value.location.x - 6) / tabWidth) - 0.5
                        dragFraction = min(max(raw, 0), CGFloat(items.count - 1))
                    }
                    .onEnded { _ in
                        let target = min(max(Int(dragFraction.rounded()), 0), items.count - 1)
                        withAnimation(motionEnabled ? LgMotion.springBouncy : nil) {
                            isDragging = false
                        }
                        if target != selectedIndex {
                            LgHaptics.perform(.tick)
                            triggerBounce(for: items[target].id)
                            onSelect(items[target])
                        }
                    }
            )
        }
        .frame(height: 60)
        .lgGlassSurface(
            shape: RoundedRectangle(cornerRadius: 30, style: .continuous),
            fillColor: Color.white.opacity(0.13),
            borderColor: Color.white.opacity(0.24),
            useMaterial: true
        )
    }

    private func tabButton(item: LgBottomBarItem, selected: Bool) -> some View {
        let iconTint: Color = selected ? .white : (warmTint ? LgColors.warmLabel.opacity(0.70) : LgColors.label3)
        let textColor: Color = selected ? .white : (warmTint ? LgColors.warmLabel.opacity(0.70) : LgColors.label2)
        let isBouncing = bounceTabId == item.id

        return Button {
            triggerBounce(for: item.id)
            onSelect(item)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: selected ? item.filledSystemName : item.outlineSystemName)
                    .font(.system(size: 21, weight: .regular))
                    .foregroundColor(iconTint)
                    .frame(width: 24, height: 24)
                    .scaleEffect(isBouncing ? 0.86 : 1.0)
                    .animation(motionEnabled ? LgMotion.springBouncy : nil, value: isBouncing)

                Text(item.label)
                    .lgTextStyle(LgType.caption2.withWeight(selected ? .semibold : .medium))
                    .foregroundColor(textColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func triggerBounce(for id: String) {
        guard motionEnabled else { return }
        bounceTabId = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            bounceTabId = nil
        }
    }
}
