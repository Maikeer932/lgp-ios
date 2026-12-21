import SwiftUI

struct ServerSheetItemUi: Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String
    var timeText: String? = nil
    let avatarLetter: String
    let isGallery: Bool
    let isSelected: Bool
    var iconUrl: String? = nil
}

/// 统一的服务器切换弹层（单层 LgBottomSheet 外壳 + ServerSwitchSheetContent，AppRootView 与截图场景共用）。
struct ServerSwitchSheetOverlay: View {
    @Binding var isPresented: Bool
    let servers: [ServerSheetItemUi]
    var onSelect: (ServerSheetItemUi) -> Void = { _ in }
    var onManage: () -> Void = {}
    var onAddServer: () -> Void = {}

    var body: some View {
        LgBottomSheet(
            isPresented: $isPresented,
            title: "切换服务器",
            trailingTitle: "管理",
            onTrailingTap: onManage,
            fitContent: true,
            maxHeightRatio: 0.60,
            topCornerRadius: 26
        ) {
            ServerSwitchSheetContent(
                servers: servers,
                onSelect: onSelect,
                onAddServer: onAddServer
            )
        }
    }
}

/// 服务器切换底部弹层内部内容（只画服务器列表与"添加服务器"行，外壳由 LgBottomSheet 统一负责）。
struct ServerSwitchSheetContent: View {
    let servers: [ServerSheetItemUi]
    var onSelect: (ServerSheetItemUi) -> Void = { _ in }
    var onAddServer: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 服务器分组列表（较多时可滚动）
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(Array(servers.enumerated()), id: \.element.id) { idx, server in
                        Button {
                            onSelect(server)
                        } label: {
                            HStack(spacing: 12) {
                                ServerAvatarBadge(
                                    iconUrl: server.iconUrl,
                                    letter: server.avatarLetter,
                                    backgroundColor: server.isGallery ? LgColors.galleryAvatar : LgColors.otherServerAvatar,
                                    size: 44,
                                    fontSize: 16
                                )

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .center, spacing: 6) {
                                        Text(server.name)
                                            .lgTextStyle(LgType.headline)
                                            .foregroundColor(LgColors.label)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        if let timeText = server.timeText, !timeText.isEmpty {
                                            Text(timeText)
                                                .lgTextStyle(LgType.caption1, tabularNums: true)
                                                .foregroundColor(LgColors.label3)
                                                .lineLimit(1)
                                        }
                                    }
                                    Text(server.subtitle)
                                        .lgTextStyle(LgType.footnote, tabularNums: true)
                                        .foregroundColor(LgColors.label2)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                if server.isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundColor(LgColors.tint)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if idx < servers.count - 1 {
                            Rectangle()
                                .fill(LgColors.glassSeparator)
                                .frame(height: 1)
                                .padding(.leading, 64)
                                .padding(.trailing, 14)
                        }
                    }
                }
            }
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: true)
            .lgGlassSurface(
                shape: RoundedRectangle(cornerRadius: 20, style: .continuous),
                fillColor: LgColors.glassFillGroup,
                borderColor: LgColors.glassBorderSubtle,
                useMaterial: false
            )

            // 添加服务器按钮
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .medium))
                Text("添加服务器")
                    .lgTextStyle(LgType.headline)
                Spacer()
            }
            .foregroundColor(LgColors.label)
            .padding(.horizontal, 14)
        .padding(.bottom, 14)
            .frame(height: 52)
            .lgLiquidGlassButton(
                shape: RoundedRectangle(cornerRadius: 16, style: .continuous),
                fill: LgLiquidGlassDefaults.clearFill,
                useMaterial: false,
                action: onAddServer
            )
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
    }
}

/// 服务器圆形头像（有自定义 iconUrl 时优先显示图片，否则显示首字母圆底，三处统一复用）。
struct ServerAvatarBadge: View {
    let iconUrl: String?
    let letter: String
    let backgroundColor: Color
    var size: CGFloat = 38
    var fontSize: CGFloat = 15

    var body: some View {
        ZStack {
            Circle().fill(backgroundColor)
            Text(letter)
                .font(.system(size: fontSize, weight: .bold))
                .foregroundColor(.white)
            if let raw = iconUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty,
               let url = URL(string: raw) {
                LgCachedImage(url: url, contentMode: .fill)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}
