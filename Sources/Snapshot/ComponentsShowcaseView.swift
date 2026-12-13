import SwiftUI

/// T1 通用组件总览页（`-ui-snapshot components`）。
struct ComponentsShowcaseView: View {
    @State private var switchOff = false
    @State private var switchOn = true
    @State private var rowToggle = true
    @State private var segmentIndex = 0

    var body: some View {
        ZStack {
            LgAmbientBackdrop(preset: .home, accentColor: LgColors.liuguangStart.opacity(0.35))

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: LgSpacing.s16) {
                    // 1. 流光下拉刷新 + 顶部横幅
                    VStack(spacing: LgSpacing.s8) {
                        LgLiuguangRefreshIndicator(pullProgress: 0.78, isRefreshing: false)
                        LgTopBannerPill(
                            message: LgBannerMessage(id: 1, text: "已切换到主线线路", tone: .success, durationMillis: 2000)
                        )
                    }

                    // 2. 液态玻璃按钮
                    VStack(spacing: LgSpacing.s8) {
                        HStack(spacing: LgSpacing.s12) {
                            LgPrimaryButton(title: "主按钮", systemImage: "play.fill", action: {})
                            LgSecondaryButton(title: "次按钮", systemImage: "heart", action: {})
                        }
                        HStack(spacing: LgSpacing.s12) {
                            LgLiquidGlassIconButton(systemName: "chevron.left", action: {})
                            LgLiquidGlassIconButton(systemName: "magnifyingglass", action: {})
                            LgLiquidGlassIconButton(systemName: "ellipsis", darkScrim: true, action: {})
                            LgLiquidGlassIconButton(systemName: "lock", enabled: false, action: {})
                            Spacer()
                            LgTextButton(title: "文字", action: {})
                            LgTextButton(title: "删除", destructive: true, action: {})
                        }
                    }

                    // 3. 分段控件 + 开关
                    HStack(spacing: LgSpacing.s12) {
                        LgSegmentedControl(options: ["适应", "铺满", "拉伸"], selectedIndex: $segmentIndex)
                        LgSwitch(isOn: $switchOff)
                        LgSwitch(isOn: $switchOn)
                    }

                    // 4. 分组列表
                    LgGroupedSection(header: "播放与线路") {
                        LgGroupedRow(
                            title: "服务器线路",
                            leadingSystemImage: "server.rack",
                            trailing: .chevron(value: "主线路", showOnlineDot: true),
                            onClick: {}
                        )
                        LgGroupedRow(
                            title: "硬件解码",
                            subtitle: "降低发热与耗电",
                            leadingSystemImage: "cpu",
                            trailing: .toggle(isOn: $rowToggle)
                        )
                        LgGroupedRow(
                            title: "当前版本",
                            leadingSystemImage: "info.circle",
                            trailing: .value(text: "0.5.0"),
                            showDivider: false
                        )
                    }

                    // 5. 海报卡与继续观看横卡
                    HStack(alignment: .top, spacing: LgSpacing.cardGap) {
                        LgPosterCard(
                            title: "示例影片 A",
                            subtitle: "2026",
                            placeholderKey: "sample-poster-a",
                            cardWidth: 108,
                            badgeText: "4K"
                        )
                        LgContinueWatchingCard(
                            cardKey: "sample-continue-b",
                            title: "示例剧集 B",
                            subtitle: "第 1 季 第 3 集",
                            remainingBadge: "剩余 24 分钟",
                            progressFraction: 0.62,
                            cardWidth: nil
                        )
                    }

                    // 6. 玻璃对话框预览
                    LgGlassDialogCard(
                        title: "删除观看记录",
                        confirmText: "删除",
                        onConfirm: {},
                        dismissText: "取消",
                        onDismissButton: {},
                        destructive: true
                    ) {
                        Text("将从继续观看中移除")
                            .lgTextStyle(LgType.subhead)
                            .foregroundColor(LgColors.label2)
                    }

                    // 7. 底部弹层、操作表与空状态预览
                    LgBottomSheetCardPreview(title: "选择字幕", bodyText: "简体中文（内置）")

                    LgActionSheetContent(
                        title: "更多操作",
                        actions: [
                            LgActionSheetItem(label: "复制片名", action: {}),
                            LgActionSheetItem(label: "删除服务器", isDestructive: true, action: {}),
                        ],
                        onDismiss: {}
                    )

                    LgEmptyState(
                        title: "暂无内容",
                        description: "稍后刷新或切换分类查看",
                        actionLabel: "重新加载",
                        onAction: {}
                    )
                }
                .padding(.horizontal, LgSpacing.pageHorizontal)
                .padding(.top, LgSpacing.s12)
                .padding(.bottom, LgSpacing.s32)
            }
        }
        .preferredColorScheme(.dark)
    }
}
