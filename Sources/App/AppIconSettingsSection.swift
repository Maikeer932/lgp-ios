import SwiftUI
import UIKit

enum DesktopIcon {
    static let names = [
        "默认",
        "曜石橙", "极光蓝", "朱砂", "松石绿", "日光黄", "暮紫", "海盐", "珊瑚", "铂银", "冰川青",
        "落日放映", "极夜", "熔金", "青柠浪", "云霞", "蓝调", "红移", "孔雀蓝", "星芒", "橘子汽水",
        "克莱因蓝", "朱橘", "松针", "淡丁香", "墨黑", "印章红", "天际蓝", "莓果", "电光绿", "深海珊瑚",
        "番茄红", "柿子橙", "覆盆子", "葡萄紫", "群青", "孔雀绿", "丹宁蓝", "夜光橙", "奶油红", "琥珀黄",
        "潮汐"
    ]

    static func number(_ index: Int) -> String { String(format: "%02d", index) }
    static func key(_ index: Int) -> String? { index == 0 ? nil : "Icon" + number(index) }

    @MainActor static var current: Int {
        let active = UIApplication.shared.alternateIconName
        return names.indices.first { key($0) == active } ?? 0
    }
}

struct AppIconSettingsSection: View {
    var activeIndex: Int? = nil
    var onOpenPicker: () -> Void = {}
    @State private var fallbackActive = 0
    @Environment(\.scenePhase) private var phase

    private var displayedIndex: Int {
        let raw = activeIndex ?? fallbackActive
        return DesktopIcon.names.indices.contains(raw) ? raw : 0
    }

    var body: some View {
        LgGroupedRow(
            title: "应用图标",
            leadingSystemImage: "app.dashed",
            leadingIconTint: .indigo,
            trailing: .chevron(value: DesktopIcon.names[displayedIndex]),
            onClick: onOpenPicker
        )
        .accessibilityIdentifier("settings_app_icon")
        .onAppear { fallbackActive = DesktopIcon.current }
        .onChange(of: phase) { if $0 == .active { fallbackActive = DesktopIcon.current } }
    }
}

struct DesktopIconPickerSheetContent: View {
    @Binding var active: Int
    @Binding var applying: Bool
    let onApply: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            group("经典", [0, 41])
            group("精选配色", Array(1...10))
            group("流光渐变", Array(11...20))
            group("纯色", Array(21...30))
            group("双色", Array(31...40))
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
    }

    private func group(_ title: String, _ icons: [Int]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .lgTextStyle(LgType.headline)
                .foregroundColor(LgColors.label)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 12)], spacing: 16) {
                ForEach(icons, id: \.self) { index in
                    Button { onApply(index) } label: {
                        tile(index)
                    }
                    .buttonStyle(.plain)
                    .disabled(applying)
                    .accessibilityLabel(Text(DesktopIcon.names[index]))
                    .accessibilityAddTraits(index == active ? .isSelected : [])
                    .accessibilityIdentifier("desktop_icon_" + DesktopIcon.number(index))
                }
            }
        }
    }

    private func tile(_ index: Int) -> some View {
        let chosen = index == active
        let code = DesktopIcon.number(index)
        return VStack(spacing: 8) {
            Image("IconPreview" + code)
                .resizable()
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if chosen {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white, LgColors.tint)
                            .offset(x: 4, y: 4)
                    }
                }
            Text((index == 0 ? "" : code + " ") + DesktopIcon.names[index])
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundColor(chosen ? LgColors.tint : LgColors.label)
        }
    }
}