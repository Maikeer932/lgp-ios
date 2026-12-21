import SwiftUI

enum SettingsRoutePolicy {
    static func choices(_ profile: ServerProfile) -> [SettingsRouteRowUi] {
        let auto = !profile.isGallery && profile.urls.count > 1
        var rows: [SettingsRouteRowUi] = []
        if auto {
            rows.append(.init(id: -1, title: "自动选择最快线路", url: "", isSelected: profile.lockedUrlIndex == nil))
        }
        let selected = profile.lockedUrlIndex ?? profile.activeUrlIndex
        for (index, url) in profile.urls.enumerated() {
            let name = profile.isGallery
                ? (ServerProfile.isGalleryLine2Url(url) ? "流光白线" : "主线路")
                : "线路 \(index + 1)"
            rows.append(.init(id: index, title: name, url: url,
                              isSelected: selected == index && (!auto || profile.lockedUrlIndex != nil)))
        }
        return rows
    }

    static func select(_ index: Int, profile: ServerProfile, measured: ServerProfile?) -> ServerProfile? {
        var next = profile
        if let measured, measured.id == profile.id, measured.urls == profile.urls {
            next.lastLatencyCheckMs = measured.lastLatencyCheckMs
            next.lastMeasuredLatencyMs = measured.lastMeasuredLatencyMs
        }
        if index == -1 {
            guard !profile.isGallery, profile.urls.count > 1,
                  let measured, measured.id == profile.id, measured.urls == profile.urls,
                  measured.lockedUrlIndex == nil, !measured.lastMeasuredLatencyMs.isEmpty else { return nil }
            next.activeUrlIndex = measured.activeUrlIndex
            next.lockedUrlIndex = nil
        } else {
            guard profile.urls.indices.contains(index) else { return nil }
            next.activeUrlIndex = index
            next.lockedUrlIndex = index
        }
        return next
    }
}

struct PlaybackRouteSheetContent: View {
    let server: ServerProfile
    let apiClient: EmbyApiClient
    let apply: (Int, ServerProfile?) -> Void
    let onDismiss: () -> Void
    @State private var measured: ServerProfile?
    @State private var wantsAutomatic = false
    @State private var error: String?
    @State private var finished = false

    private func select(_ index: Int) {
        guard !finished else { return }
        if index == -1 {
            guard let measured else { wantsAutomatic = true; return }
            guard !measured.lastMeasuredLatencyMs.isEmpty else {
                error = "未测得可用线路，请手动选择"
                return
            }
        }
        wantsAutomatic = false
        finished = true
        apply(index, measured)
        onDismiss()
    }

    private func latency(_ route: SettingsRouteRowUi) -> String {
        if route.id == -1 { return wantsAutomatic ? "测速中…" : "" }
        let url = route.url.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let measured else { return "测速中…" }
        if let ms = measured.lastMeasuredLatencyMs[url] { return "\(ms) ms" }
        return "未测得"
    }

    var body: some View {
        let rows = SettingsRoutePolicy.choices(server)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { route in
                LgGroupedRow(
                    title: route.title,
                    subtitle: server.isGallery || route.id < 0 ? nil : URL(string: route.url)?.host,
                    leadingSystemImage: route.isSelected ? "checkmark.circle.fill" : "circle",
                    leadingIconTint: route.isSelected ? LgColors.tint : LgColors.label3,
                    trailing: .value(text: latency(route), color: LgColors.label2),
                    showDivider: route.id != rows.last?.id,
                    onClick: { select(route.id) }
                )
            }
            Text(error ?? (server.isGallery
                ? "仅对当前服务器生效。流光白线仅对已获授权的账号开放。"
                : "仅对当前服务器生效。手动选择后将固定使用该线路。"))
                .lgTextStyle(LgType.caption1)
                .foregroundColor(error != nil ? LgColors.danger : LgColors.label3)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
        }
        .padding(.top, 4)
        .foregroundStyle(LgColors.label)
        .onDisappear {
            finished = true
            wantsAutomatic = false
        }
        .task(id: server.id) {
            var profile = server
            profile.lockedUrlIndex = nil
            let result = await ServerRouteSelector.probeAndSelectFastest(profile) { [apiClient] base in
                await apiClient.probeRouteLatencyMs(baseUrl: base)
            }
            guard !Task.isCancelled, !finished else { return }
            measured = result
            if wantsAutomatic {
                wantsAutomatic = false
                select(-1)
            }
        }
    }
}

struct PlaybackRouteSheet: View {
    let server: ServerProfile
    let apiClient: EmbyApiClient
    let apply: (Int, ServerProfile?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PlaybackRouteSheetContent(
            server: server,
            apiClient: apiClient,
            apply: apply,
            onDismiss: { dismiss() }
        )
    }
}
