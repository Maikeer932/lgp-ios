import SwiftUI

struct ServerSheetItemUi: Identifiable, Equatable {
    let id: String
    let name: String
    let subtitle: String
    let avatarLetter: String
    let isGallery: Bool
    let isSelected: Bool
}

/// 服务器切换底部弹层内容（1:1 照抄安卓 ServerSwitchSheetContent，对应截图 05_server_sheet）。
struct ServerSwitchSheetContent: View {
    let servers: [ServerSheetItemUi]
    var onSelect: (ServerSheetItemUi) -> Void = { _ in }
    var onManage: () -> Void = {}
    var onAddServer: () -> Void = {}

    var body: some View {
        let shape = LgTopRoundedRectangle(radius: 26)
        VStack(alignment: .leading, spacing: 14) {
            // 顶部拖动条
            HStack {
                Spacer()
                Capsule(style: .continuous)
                    .fill(LgColors.sheetHandleColor)
                    .frame(width: LgSpacing.sheetHandleWidth, height: LgSpacing.sheetHandleHeight)
                Spacer()
            }
            .padding(.top, 10)

            // 标题行
            HStack {
                Text("切换服务器")
                    .lgTextStyle(LgType.title2)
                    .foregroundColor(LgColors.label)
                Spacer()
                Text("管理")
                    .lgTextStyle(LgType.subhead.withWeight(.medium))
                    .foregroundColor(LgColors.label)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .lgLiquidGlassButton(
                        shape: Capsule(style: .continuous),
                        fill: LgLiquidGlassDefaults.clearFill,
                        useMaterial: false,
                        action: onManage
                    )
            }

            // 服务器分组列表
            VStack(spacing: 0) {
                ForEach(Array(servers.enumerated()), id: \.element.id) { idx, server in
                    Button {
                        onSelect(server)
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                Circle()
                                    .fill(server.isGallery ? LgColors.galleryAvatar : LgColors.otherServerAvatar)
                                Text(server.avatarLetter)
                                    .lgTextStyle(LgType.headline.withWeight(.bold))
                                    .foregroundColor(.white)
                            }
                            .frame(width: 38, height: 38)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.name)
                                    .lgTextStyle(LgType.headline)
                                    .foregroundColor(LgColors.label)
                                    .lineLimit(1)
                                Text(server.subtitle)
                                    .lgTextStyle(LgType.footnote, tabularNums: true)
                                    .foregroundColor(LgColors.label2)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if server.isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundColor(.white)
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
            .lgGlassSurface(
                shape: RoundedRectangle(cornerRadius: 20, style: .continuous),
                fillColor: LgColors.glassFillGroup,
                borderColor: LgColors.glassBorderSubtle,
                useMaterial: false
            )

            // 添加 Emby 服务器按钮
            HStack(spacing: 8) {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .medium))
                Text("添加 Emby 服务器")
                    .lgTextStyle(LgType.headline)
                Spacer()
            }
            .foregroundColor(LgColors.label)
            .padding(.horizontal, 16)
            .frame(height: 52)
            .lgLiquidGlassButton(
                shape: RoundedRectangle(cornerRadius: 16, style: .continuous),
                fill: LgLiquidGlassDefaults.clearFill,
                useMaterial: false,
                action: onAddServer
            )
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(LgColors.glassSheetBg)
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        }
    }
}
