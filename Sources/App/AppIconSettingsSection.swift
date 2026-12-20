import SwiftUI
import UIKit

private enum DesktopIcon {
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
    @State private var active = 0
    @State private var presented = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        LgGroupedSection(header: "外观") {
            LgGroupedRow(
                title: "桌面图标",
                leadingSystemImage: "app.dashed",
                trailing: .chevron(value: DesktopIcon.names[active]),
                showDivider: false,
                onClick: { presented = true }
            )
            .accessibilityIdentifier("settings_app_icon")
        }
        .onAppear { active = DesktopIcon.current }
        .onChange(of: phase) { if $0 == .active { active = DesktopIcon.current } }
        .sheet(isPresented: $presented) {
            DesktopIconPicker(active: $active)
        }
    }
}

private struct DesktopIconPicker: View {
    @Binding var active: Int
    @Environment(\.dismiss) private var dismiss
    @State private var applying = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    group("经典", [0, 41])
                    group("精选配色", Array(1...10))
                    group("流光渐变", Array(11...20))
                    group("纯色", Array(21...30))
                    group("双色", Array(31...40))
                }
                .padding(20)
            }
            .background(LgAmbientBackdrop(preset: .settings))
            .navigationTitle("桌面图标")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("恢复默认") { apply(0) }.disabled(active == 0 || applying)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.disabled(applying)
                }
            }
        }
        .interactiveDismissDisabled(applying)
        .alert("无法更换图标", isPresented: Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func group(_ title: String, _ icons: [Int]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline).foregroundColor(LgColors.label)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 12)], spacing: 18) {
                ForEach(icons, id: \.self) { index in
                    Button { apply(index) } label: {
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

    @MainActor private func apply(_ index: Int) {
        guard !applying, active != index else { return }
        guard UIApplication.shared.supportsAlternateIcons else {
            failure = "当前设备或安装包不支持切换桌面图标。"
            return
        }
        applying = true
        UIApplication.shared.setAlternateIconName(DesktopIcon.key(index)) { error in
            DispatchQueue.main.async {
                active = DesktopIcon.current
                applying = false
                failure = error?.localizedDescription
            }
        }
    }
}