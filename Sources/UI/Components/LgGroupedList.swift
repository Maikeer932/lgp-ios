import SwiftUI

struct GroupRowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.white.opacity(configuration.isPressed ? 0.115 : 0))
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct LgGroupedSection<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var solid
    var header: String? = nil
    var footer: String? = nil
    var warmTint: Bool = false
    var cornerRadius: CGFloat = 24
    @ViewBuilder let content: () -> Content

    private var headerColor: Color {
        warmTint ? LgColors.warmLabel.opacity(0.60) : LgColors.label2
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let header, !header.isEmpty {
                Text(header)
                    .lgTextStyle(LgType.footnote.withWeight(.medium))
                    .foregroundColor(headerColor)
                    .padding(.horizontal, LgSpacing.s16)
                    .padding(.bottom, LgSpacing.s8)
            }

            VStack(spacing: 0) {
                content()
            }
            .frame(maxWidth: .infinity)
            .background {
                let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                if solid {
                    shape.fill(LgColors.bgElevated)
                } else {
                    shape.fill(.ultraThinMaterial)
                        .overlay(shape.fill(Color.white.opacity(0.045)))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.23), .white.opacity(0.055), .white.opacity(0.14)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }

            if let footer, !footer.isEmpty {
                Text(footer)
                    .lgTextStyle(LgType.footnote)
                    .foregroundColor(headerColor)
                    .padding(.horizontal, LgSpacing.s16)
                    .padding(.top, LgSpacing.s8)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

enum LgRowTrailing {
    case none
    case chevron(value: String? = nil, showOnlineDot: Bool = false)
    case value(text: String, color: Color? = nil)
    case toggle(isOn: Binding<Bool>, enabled: Bool = true)
}

/// 玻璃分组列表行（1:1 照抄安卓 LgGroupedRow）。
struct LgGroupedRow: View {
    let title: String
    var subtitle: String? = nil
    var leadingSystemImage: String? = nil
    var leadingIconTint: Color? = nil
    var titleColor: Color? = nil
    var warmTint: Bool = false
    var trailing: LgRowTrailing = .none
    var showDivider: Bool = true
    var onClick: (() -> Void)? = nil

    private var primaryTextColor: Color {
        titleColor ?? (warmTint ? LgColors.warmLabel : LgColors.label)
    }

    private var secondaryTextColor: Color {
        warmTint ? LgColors.warmLabel.opacity(0.62) : LgColors.label2
    }

    private var chevronTint: Color {
        warmTint ? LgColors.warmLabel.opacity(0.50) : LgColors.label3
    }

    @Environment(\.colorSchemeContrast) private var contrast

    private var dividerStartPadding: CGFloat {
        leadingSystemImage != nil ? 50 : 14
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let onClick {
                    Button(action: onClick) {
                        rowContent
                    }
                    .buttonStyle(GroupRowPress())
                } else {
                    rowContent
                }
            }

            if showDivider && contrast == .increased {
                Rectangle()
                    .fill(LgColors.glassSeparator)
                    .frame(height: 1)
                    .padding(.leading, dividerStartPadding)
                    .padding(.trailing, 14)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var rowContent: some View {
        HStack(spacing: 0) {
            if let leadingSystemImage {
                Image(systemName: leadingSystemImage)
                    .font(.system(size: 20, weight: .regular))
                    .foregroundColor(leadingIconTint ?? primaryTextColor)
                    .frame(width: 24, height: 24)
                    .padding(.trailing, 12)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .lgTextStyle(LgType.headline.withWeight(.medium))
                    .foregroundColor(primaryTextColor)
                    .lineLimit(2)
                    .truncationMode(.tail)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .lgTextStyle(LgType.footnote)
                        .foregroundColor(secondaryTextColor)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            trailingView
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: LgSpacing.groupedRowMinHeight)
        .padding(.horizontal, 14)
        .padding(.vertical, 3)
        .clipped()
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var trailingView: some View {
        switch trailing {
        case .none:
            EmptyView()
        case let .value(text, color):
            Text(text)
                .lgTextStyle(LgType.callout, tabularNums: true)
                .foregroundColor(color ?? secondaryTextColor)
                .lineLimit(2)
                .padding(.leading, 10)
        case let .chevron(value, showOnlineDot):
            HStack(spacing: 0) {
                if showOnlineDot {
                    ZStack {
                        Circle()
                            .fill(LgColors.onlineDot.opacity(0.25))
                            .frame(width: 14, height: 14)
                        Circle()
                            .fill(LgColors.onlineDot)
                            .frame(width: 8, height: 8)
                    }
                    .padding(.trailing, 8)
                }
                if let value, !value.isEmpty {
                    Text(value)
                        .lgTextStyle(LgType.callout, tabularNums: true)
                        .foregroundColor(secondaryTextColor)
                        .lineLimit(2)
                        .padding(.trailing, 6)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(chevronTint)
            }
            .padding(.leading, 10)
        case let .toggle(isOn, enabled):
            LgSwitch(isOn: isOn, enabled: enabled)
                .accessibilityLabel(title)
                .padding(.leading, 12)
        }
    }
}
