import SwiftUI

/// 服务器编辑底部弹层内容（1:1 照抄安卓 ServerManageScreen.kt 754-1107 行）。
struct ServerEditSheetContent: View {
    let serverName: String
    let isGallery: Bool
    var isActiveServer: Bool = true
    var saving: Bool = false
    var errorMessage: String? = nil

    @State private var remark: String
    @State private var urls: [String]
    @State private var lockedIndex: Int?
    @State private var newLine: String = ""
    @State private var username: String
    @State private var password: String = ""
    @State private var passwordVisible: Bool = false
    @State private var iconUrlText: String
    @State private var showIconPicker: Bool = false

    var iconPackStore: ServerIconPackStore = .shared
    var urlSession: URLSession = .shared
    var externalIconUrl: String? = nil
    var onOpenIconPicker: (() -> Void)? = nil
    var onSwitchToServer: () -> Void = {}
    var onIconUrlChange: (String?) -> Void = { _ in }
    var onSave: (_ remark: String, _ urls: [String], _ lockedIndex: Int?, _ username: String, _ password: String, _ iconUrl: String?) -> Void = { _, _, _, _, _, _ in }
    var onRequestDelete: () -> Void = {}

    init(
        serverName: String,
        initialRemark: String,
        initialUrls: [String],
        initialLockedIndex: Int?,
        initialUsername: String,
        isGallery: Bool,
        isActiveServer: Bool = true,
        saving: Bool = false,
        errorMessage: String? = nil,
        initialIconUrl: String? = nil,
        iconPackStore: ServerIconPackStore = .shared,
        urlSession: URLSession = .shared,
        onOpenIconPicker: (() -> Void)? = nil,
        onSwitchToServer: @escaping () -> Void = {},
        onIconUrlChange: @escaping (String?) -> Void = { _ in },
        onSave: @escaping (_ remark: String, _ urls: [String], _ lockedIndex: Int?, _ username: String, _ password: String, _ iconUrl: String?) -> Void = { _, _, _, _, _, _ in },
        onRequestDelete: @escaping () -> Void = {}
    ) {
        self.serverName = serverName
        self.isGallery = isGallery
        self.isActiveServer = isActiveServer
        self.saving = saving
        self.errorMessage = errorMessage
        self.iconPackStore = iconPackStore
        self.urlSession = urlSession
        self.externalIconUrl = initialIconUrl
        self.onOpenIconPicker = onOpenIconPicker
        self.onSwitchToServer = onSwitchToServer
        self.onIconUrlChange = onIconUrlChange
        self.onSave = onSave
        self.onRequestDelete = onRequestDelete
        _remark = State(initialValue: initialRemark)
        _urls = State(initialValue: initialUrls)
        _lockedIndex = State(initialValue: initialLockedIndex)
        _username = State(initialValue: initialUsername)
        _iconUrlText = State(initialValue: initialIconUrl ?? "")
    }

    private var previewLetter: String {
        let trimmed = remark.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = trimmed.isEmpty ? serverName : trimmed
        return String(source.prefix(1)).uppercased().isEmpty ? "E" : String(source.prefix(1)).uppercased()
    }

    var body: some View {
        ZStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    if !isActiveServer {
                        LgSecondaryButton(
                            title: "切换为当前服务器",
                            cornerRadius: 14,
                            useMaterial: false,
                            action: onSwitchToServer
                        )
                    }

                    // 备注名
                    VStack(alignment: .leading, spacing: 6) {
                        Text("备注名（默认：\(serverName)）")
                            .lgTextStyle(LgType.caption1)
                            .foregroundColor(LgColors.label2)
                        TextField("备注名（默认：\(serverName)）", text: $remark)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .lgTextStyle(LgType.body)
                            .foregroundColor(LgColors.label)
                            .padding(.horizontal, 14)
                            .frame(height: 46)
                            .lgGlassSurface(
                                shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                                fillColor: LgColors.glassFill,
                                borderColor: LgColors.glassBorderSubtle,
                                useMaterial: false
                            )
                    }

                    // 服务器图标预览与更换入口
                    HStack(spacing: 12) {
                        ServerAvatarBadge(
                            iconUrl: iconUrlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : iconUrlText,
                            letter: previewLetter,
                            backgroundColor: isGallery ? LgColors.galleryAvatar : LgColors.otherServerAvatar,
                            size: 44,
                            fontSize: 17
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("服务器图标")
                                .lgTextStyle(LgType.subhead.withWeight(.medium))
                                .foregroundColor(LgColors.label)
                            Text(iconUrlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                 ? "点击更换或导入多组图标库"
                                 : "已设置自定义图标 · 点击更换")
                                .lgTextStyle(LgType.caption1)
                                .foregroundColor(LgColors.label2)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)

                        HStack(spacing: 8) {
                            if !iconUrlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("恢复默认")
                                    .lgTextStyle(LgType.footnote)
                                    .foregroundColor(LgColors.label2)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .lgLiquidGlassButton(
                                        shape: Capsule(style: .continuous),
                                        fill: LgLiquidGlassDefaults.clearFill,
                                        useMaterial: false
                                    ) {
                                        iconUrlText = ""
                                        onIconUrlChange(nil)
                                    }
                            }

                            Text("更换图标")
                                .lgTextStyle(LgType.footnote.withWeight(.medium))
                                .foregroundColor(LgColors.accentBlue)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(LgColors.accentBlue.opacity(0.18))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let onOpenIconPicker {
                            onOpenIconPicker()
                        } else {
                            showIconPicker = true
                        }
                    }

                    // 服务器线路
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(isGallery ? "服务器地址（固定主线路）" : "服务器线路")
                                .lgTextStyle(LgType.footnote)
                                .foregroundColor(LgColors.label2)
                            Spacer()
                            if !isGallery && lockedIndex != nil {
                                Text("恢复自动选线")
                                    .lgTextStyle(LgType.footnote)
                                    .foregroundColor(LgColors.accentBlue)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .lgLiquidGlassButton(
                                        shape: Capsule(style: .continuous),
                                        fill: LgLiquidGlassDefaults.clearFill,
                                        useMaterial: false
                                    ) {
                                        lockedIndex = nil
                                    }
                            }
                        }

                        ForEach(Array(urls.enumerated()), id: \.offset) { idx, url in
                            let isLocked = lockedIndex == idx
                            HStack(spacing: 8) {
                                Text(url)
                                    .lgTextStyle(LgType.footnote, tabularNums: true)
                                    .foregroundColor(LgColors.label)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if isLocked {
                                    Text("已锁定")
                                        .lgTextStyle(LgType.caption1)
                                        .foregroundColor(LgColors.accentBlue)
                                }
                                if !isGallery && urls.count > 1 {
                                    Text("删除")
                                        .lgTextStyle(LgType.caption1)
                                        .foregroundColor(LgColors.danger)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .onTapGesture {
                                            urls.remove(at: idx)
                                            if lockedIndex == idx {
                                                lockedIndex = nil
                                            } else if let cur = lockedIndex, cur > idx {
                                                lockedIndex = cur - 1
                                            }
                                        }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .lgGlassSurface(
                                shape: RoundedRectangle(cornerRadius: 12, style: .continuous),
                                fillColor: isLocked ? LgColors.accentBlue.opacity(0.16) : LgColors.glassFill,
                                borderColor: isLocked ? LgColors.accentBlue : LgColors.glassBorderSubtle,
                                useMaterial: false
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if !isGallery {
                                    lockedIndex = idx
                                }
                            }
                        }

                        if !isGallery {
                            HStack(spacing: 8) {
                                TextField("添加线路地址", text: $newLine)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .keyboardType(.URL)
                                    .lgTextStyle(LgType.footnote)
                                    .foregroundColor(LgColors.label)
                                    .padding(.horizontal, 12)
                                    .frame(height: 44)
                                    .lgGlassSurface(
                                        shape: RoundedRectangle(cornerRadius: 12, style: .continuous),
                                        fillColor: LgColors.glassFill,
                                        borderColor: LgColors.glassBorderSubtle,
                                        useMaterial: false
                                    )

                                Text("添加")
                                    .lgTextStyle(LgType.footnote.withWeight(.medium))
                                    .foregroundColor(LgColors.label)
                                    .padding(.horizontal, 16)
                                    .frame(height: 44)
                                    .lgLiquidGlassButton(
                                        shape: RoundedRectangle(cornerRadius: 12, style: .continuous),
                                        fill: LgLiquidGlassDefaults.clearFill,
                                        useMaterial: false
                                    ) {
                                        let candidate = ServerUrlParser.buildCandidateUrls(rawAddress: newLine).first ?? ""
                                        if !candidate.isEmpty && !urls.contains(candidate) {
                                            urls.append(candidate)
                                        }
                                        newLine = ""
                                    }
                            }
                        }
                    }

                    // 用户名
                    VStack(alignment: .leading, spacing: 6) {
                        Text("用户名")
                            .lgTextStyle(LgType.caption1)
                            .foregroundColor(LgColors.label2)
                        TextField("用户名", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .lgTextStyle(LgType.body)
                            .foregroundColor(LgColors.label)
                            .padding(.horizontal, 14)
                            .frame(height: 46)
                            .lgGlassSurface(
                                shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                                fillColor: LgColors.glassFill,
                                borderColor: LgColors.glassBorderSubtle,
                                useMaterial: false
                            )
                    }

                    // 密码
                    VStack(alignment: .leading, spacing: 6) {
                        Text("密码（修改账号或重登时填写）")
                            .lgTextStyle(LgType.caption1)
                            .foregroundColor(LgColors.label2)
                        HStack(spacing: 8) {
                            Group {
                                if passwordVisible {
                                    TextField("密码（修改账号或重登时填写）", text: $password)
                                } else {
                                    SecureField("密码（修改账号或重登时填写）", text: $password)
                                }
                            }
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .lgTextStyle(LgType.body)
                            .foregroundColor(LgColors.label)

                            Button {
                                passwordVisible.toggle()
                            } label: {
                                Image(systemName: passwordVisible ? "eye" : "eye.slash")
                                    .font(.system(size: 16))
                                    .foregroundColor(passwordVisible ? LgColors.accentBlue : LgColors.label2)
                                    .frame(width: 32, height: 32)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 46)
                        .lgGlassSurface(
                            shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                            fillColor: LgColors.glassFill,
                            borderColor: LgColors.glassBorderSubtle,
                            useMaterial: false
                        )
                    }

                    if let errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .lgTextStyle(LgType.footnote)
                            .foregroundColor(LgColors.danger)
                    }

                    LgPrimaryButton(
                        title: saving ? "保存中..." : "保存修改",
                        enabled: !saving,
                        cornerRadius: 14,
                        useMaterial: false
                    ) {
                        let cleanedIcon = iconUrlText.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(remark, urls, lockedIndex, username, password, cleanedIcon.isEmpty ? nil : cleanedIcon)
                    }

                    HStack {
                        Spacer()
                        LgTextButton(
                            title: "删除服务器",
                            destructive: true,
                            useMaterial: false,
                            action: onRequestDelete
                        )
                        Spacer()
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 20)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
            }

            if onOpenIconPicker == nil && showIconPicker {
                LgBottomSheet(
                    isPresented: $showIconPicker,
                    title: "选择服务器图标",
                    initialDetent: .full
                ) {
                    ServerIconPickerSheetContent(
                        currentIconUrl: iconUrlText,
                        iconPackStore: iconPackStore,
                        urlSession: urlSession,
                        onSelectIcon: { selected in
                            iconUrlText = selected ?? ""
                            onIconUrlChange(selected)
                            showIconPicker = false
                        }
                    )
                }
            }
        }
        .onChange(of: externalIconUrl) { next in
            iconUrlText = next ?? ""
        }
    }
}

/// 独立服务器图标选择弹层内容（1:1 照抄安卓 ServerManageScreen.kt 1117-1369 行）。
struct ServerIconPickerSheetContent: View {
    let currentIconUrl: String
    var iconPackStore: ServerIconPackStore = .shared
    var urlSession: URLSession = .shared
    var previewPacks: [ServerIconPackSource]? = nil
    var onSelectIcon: (String?) -> Void = { _ in }

    @State private var packs: [ServerIconPackSource] = []
    @State private var searchQuery: String = ""
    @State private var newPackUrl: String = ""
    @State private var directUrl: String = ""
    @State private var importing: Bool = false
    @State private var statusMsg: String? = nil

    private var allIcons: [ServerIconItem] {
        iconPackStore.mergedIcons(packs)
    }

    private var filteredIcons: [ServerIconItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return allIcons }
        return allIcons.filter {
            $0.name.lowercased().contains(q) || $0.url.lowercased().contains(q)
        }
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 搜索框
            TextField("搜索图标（共 \(allIcons.count) 个）", text: $searchQuery)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .lgTextStyle(LgType.subhead)
                .foregroundColor(LgColors.label)
                .padding(.horizontal, 14)
                .frame(height: 44)
                .lgGlassSurface(
                    shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                    fillColor: LgColors.glassFill,
                    borderColor: LgColors.glassBorderSubtle,
                    useMaterial: false
                )

            // 添加图标库链接
            HStack(spacing: 8) {
                TextField("添加图标库链接（可添加多个 JSON/URL）", text: $newPackUrl)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .lgTextStyle(LgType.footnote)
                    .foregroundColor(LgColors.label)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .lgGlassSurface(
                        shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                        fillColor: LgColors.glassFill,
                        borderColor: LgColors.glassBorderSubtle,
                        useMaterial: false
                    )

                let canImport = !importing && !newPackUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Text(importing ? "导入中" : "添加")
                    .lgTextStyle(LgType.footnote.withWeight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .lgLiquidGlassButton(
                        shape: RoundedRectangle(cornerRadius: 12, style: .continuous),
                        fill: canImport ? LgColors.accentBlue : LgColors.glassFill,
                        useMaterial: false,
                        enabled: canImport
                    ) {
                        importPack()
                    }
            }

            // 已添加图标库标签（可逐个移除）
            if !packs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(packs) { pack in
                            HStack(spacing: 6) {
                                Text("\(pack.name) (\(pack.icons.count))")
                                    .lgTextStyle(LgType.caption1)
                                    .foregroundColor(LgColors.label)
                                    .lineLimit(1)

                                Button {
                                    packs = iconPackStore.removePack(url: pack.url)
                                    statusMsg = "已移除「\(pack.name)」"
                                } label: {
                                    Text("×")
                                        .lgTextStyle(LgType.footnote.withWeight(.bold))
                                        .foregroundColor(LgColors.label2)
                                        .padding(.horizontal, 6)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.leading, 10)
                            .padding(.trailing, 4)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }

            // 直接输入单张图标 URL + 应用
            HStack(spacing: 8) {
                TextField("或直接输入单张图标 URL", text: $directUrl)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .lgTextStyle(LgType.footnote)
                    .foregroundColor(LgColors.label)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .lgGlassSurface(
                        shape: RoundedRectangle(cornerRadius: 14, style: .continuous),
                        fillColor: LgColors.glassFill,
                        borderColor: LgColors.glassBorderSubtle,
                        useMaterial: false
                    )

                Text("应用")
                    .lgTextStyle(LgType.footnote.withWeight(.medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .lgLiquidGlassButton(
                        shape: RoundedRectangle(cornerRadius: 12, style: .continuous),
                        fill: Color.white.opacity(0.12),
                        useMaterial: false
                    ) {
                        let cleaned = directUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSelectIcon(cleaned.isEmpty ? nil : cleaned)
                    }
            }

            if let statusMsg, !statusMsg.isEmpty {
                Text(statusMsg)
                    .lgTextStyle(LgType.caption1)
                    .foregroundColor(statusMsg.hasPrefix("已") ? LgColors.success : LgColors.danger)
            }

            // 4 列图标网格
            if filteredIcons.isEmpty {
                VStack {
                    Spacer(minLength: 40)
                    Text(allIcons.isEmpty ? "请先在上方添加图标库链接" : "没有匹配的图标")
                        .lgTextStyle(LgType.subhead)
                        .foregroundColor(LgColors.label2)
                    Spacer(minLength: 40)
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(filteredIcons) { item in
                            let selected = currentIconUrl.trimmingCharacters(in: .whitespacesAndNewlines) == item.url
                            VStack(spacing: 6) {
                                ZStack {
                                    Circle().fill(Color.white.opacity(0.08))
                                    if let url = URL(string: item.url) {
                                        LgCachedImage(url: url, contentMode: .fill)
                                    }
                                }
                                .frame(width: 48, height: 48)
                                .clipShape(Circle())

                                Text(item.name.isEmpty ? "图标" : item.name)
                                    .lgTextStyle(LgType.caption2)
                                    .foregroundColor(selected ? LgColors.label : LgColors.label2)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 10)
                            .background(selected ? LgColors.accentBlue.opacity(0.16) : Color.white.opacity(0.045))
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                if selected {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(LgColors.accentBlue, lineWidth: 1.5)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onSelectIcon(item.url)
                            }
                        }
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .onAppear {
            directUrl = currentIconUrl
            packs = previewPacks ?? iconPackStore.loadPacks()
        }
    }

    private func importPack() {
        let target = newPackUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        importing = true
        statusMsg = nil
        Task {
            do {
                let (added, updated) = try await iconPackStore.addOrRefreshPack(rawUrl: target, session: urlSession)
                await MainActor.run {
                    packs = updated
                    newPackUrl = ""
                    statusMsg = "已添加「\(added.name)」（\(added.icons.count) 个图标）"
                    importing = false
                }
            } catch {
                await MainActor.run {
                    statusMsg = (error as? ServerIconPackError)?.errorDescription ?? "导入失败，请检查链接"
                    importing = false
                }
            }
        }
    }
}
