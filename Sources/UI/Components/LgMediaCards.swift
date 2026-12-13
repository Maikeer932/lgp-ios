import SwiftUI

/// 2:3 竖图海报卡片（1:1 照抄安卓 LgMediaCards.kt 的 LgPosterCard）。
struct LgPosterCard: View {
    let title: String
    var subtitle: String? = nil
    var imageURL: URL? = nil
    var placeholderKey: String = ""
    var cardWidth: CGFloat? = 120
    var badgeText: String? = nil
    var onClick: () -> Void = {}
    var onLongClick: (() -> Void)? = nil

    var body: some View {
        cardBody
            .frame(width: cardWidth)
            .frame(maxWidth: cardWidth == nil ? .infinity : nil)
            .lgPressScale(action: onClick)
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                    if let onLongClick {
                        LgHaptics.perform(.longPress)
                        onLongClick()
                    }
                }
            )
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Rectangle()
                    .fill(placeholderKey.isEmpty ? LgColors.bgElevated : LgColors.placeholderTone(forKey: placeholderKey))
                    .overlay {
                        if let imageURL {
                            LgCachedImage(url: imageURL, contentMode: .fill)
                        }
                    }
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .clipped()

                if let badgeText, !badgeText.isEmpty {
                    Text(badgeText)
                        .lgTextStyle(LgType.caption1, tabularNums: true)
                        .foregroundColor(LgColors.label)
                        .lineLimit(1)
                        .padding(.horizontal, LgSpacing.s8)
                        .padding(.vertical, 2)
                        .background(LgColors.playerScrim)
                        .clipShape(LgShapes.xs)
                        .padding(LgSpacing.s8)
                }
            }
            .clipShape(LgShapes.s)

            Spacer().frame(height: LgSpacing.s8)

            Text(title)
                .lgTextStyle(LgType.subhead)
                .foregroundColor(LgColors.label)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if let subtitle, !subtitle.isEmpty {
                Spacer().frame(height: 2)
                Text(subtitle)
                    .lgTextStyle(LgType.footnote, tabularNums: true)
                    .foregroundColor(LgColors.label2)
                    .lineLimit(1)
            }
        }
    }
}

/// 16:9 横图进度卡片，用于“继续观看”（1:1 照抄安卓 LgMediaCards.kt 的 LgContinueWatchingCard）。
struct LgContinueWatchingCard: View {
    let cardKey: String
    let title: String
    var subtitle: String? = nil
    var remainingBadge: String? = nil
    var imageURL: URL? = nil
    let progressFraction: CGFloat
    var cardWidth: CGFloat? = 220
    var onClick: () -> Void = {}
    var onLongClick: (() -> Void)? = nil

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @State private var animatedProgress: CGFloat = 0

    private var clampedProgress: CGFloat {
        min(max(progressFraction, 0), 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                Rectangle()
                    .fill(LgColors.placeholderTone(forKey: cardKey))
                    .overlay {
                        if let imageURL {
                            LgCachedImage(url: imageURL, contentMode: .fill)
                        }
                    }
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .clipped()

                if let remainingBadge, !remainingBadge.isEmpty {
                    Text(remainingBadge)
                        .lgTextStyle(LgType.caption1, tabularNums: true)
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.60))
                        .clipShape(LgShapes.xs)
                        .padding(.leading, 10)
                        .padding(.bottom, 12)
                }

                // 底部 3pt 进度条
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.white.opacity(0.18))
                        Rectangle()
                            .fill(Color.white)
                            .frame(width: proxy.size.width * animatedProgress)
                    }
                }
                .frame(height: 3)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Spacer().frame(height: LgSpacing.s8)

            Text(title)
                .lgTextStyle(LgType.subhead)
                .foregroundColor(LgColors.label)
                .lineLimit(1)

            if let subtitle, !subtitle.isEmpty {
                Spacer().frame(height: 2)
                Text(subtitle)
                    .lgTextStyle(LgType.footnote, tabularNums: true)
                    .foregroundColor(LgColors.label2)
                    .lineLimit(1)
            }
        }
        .frame(width: cardWidth)
        .frame(maxWidth: cardWidth == nil ? .infinity : nil)
        .lgPressScale(action: onClick)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                if let onLongClick {
                    LgHaptics.perform(.longPress)
                    onLongClick()
                }
            }
        )
        .onAppear {
            if motionEnabled {
                animatedProgress = 0
                withAnimation(.easeInOut(duration: 0.4)) {
                    animatedProgress = clampedProgress
                }
            } else {
                animatedProgress = clampedProgress
            }
        }
        .onChange(of: clampedProgress) { newValue in
            animatedProgress = newValue
        }
    }
}
