import SwiftUI

// MARK: - 一起看头像组件（支持 /lgroom/avatar 与首字母渐变兜底）

struct WatchPartyAvatarView: View {
    let userId: String
    let displayName: String
    let avatarUrl: String?
    var size: CGFloat = 24

    private var resolvedURL: URL? {
        guard let raw = avatarUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return URL(string: raw)
        }
        if raw.hasPrefix("/") {
            return URL(string: "\(ServerProfile.galleryBaseUrl)\(raw)")
        }
        return URL(string: "\(ServerProfile.galleryBaseUrl)/\(raw)")
    }

    private var initialText: String {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = trimmed.first {
            return String(first).uppercased()
        }
        return String(userId.prefix(1)).uppercased()
    }

    private var fallbackTint: Color {
        let palette: [Color] = [
            Color(red: 0.28, green: 0.52, blue: 0.96),
            Color(red: 0.60, green: 0.36, blue: 0.92),
            Color(red: 0.16, green: 0.68, blue: 0.64),
            Color(red: 0.92, green: 0.44, blue: 0.34),
            Color(red: 0.88, green: 0.60, blue: 0.22),
        ]
        let hash = abs(userId.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })
        return palette[hash % palette.count]
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(fallbackTint.opacity(0.85))
            Text(initialText)
                .font(.system(size: max(10, size * 0.44), weight: .semibold))
                .foregroundColor(.white)
            if let url = resolvedURL, !url.path.hasPrefix("/lgroom/avatar/") {
                LgCachedImage(url: url, contentMode: .fill)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

// MARK: - 播放器顶部一起看状态胶囊 + 聊天按钮

struct WatchPartyTopPill: View {
    let snapshot: WatchRoomSnapshot
    let chatExpanded: Bool
    let hasUnreadChat: Bool
    var onClickMembers: () -> Void
    var onToggleChat: () -> Void

    private var statusText: String {
        if snapshot.connectionState == .reconnecting {
            return "一起看 · 重连中"
        }
        if snapshot.roomCode == nil {
            return "一起看 · 连接中"
        }
        return "一起看 · \(snapshot.onlineCount)人"
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onClickMembers) {
                HStack(spacing: 8) {
                    if !snapshot.members.isEmpty {
                        HStack(spacing: -6) {
                            ForEach(Array(snapshot.members.prefix(3))) { member in
                                WatchPartyAvatarView(
                                    userId: member.userId,
                                    displayName: member.name,
                                    avatarUrl: member.avatarUrl,
                                    size: 22
                                )
                                .overlay(Circle().stroke(Color.black.opacity(0.5), lineWidth: 1))
                            }
                        }
                    } else {
                        Image(systemName: "person.2.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(LgColors.tint)
                    }
                    Text(statusText)
                        .lgTextStyle(LgType.footnote)
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.55), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 0.75))
            }
            .buttonStyle(.plain)

            Button(action: onToggleChat) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(
                            (chatExpanded ? LgColors.tint : Color.black.opacity(0.55)),
                            in: Circle()
                        )
                        .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 0.75))

                    if hasUnreadChat && !chatExpanded {
                        Circle()
                            .fill(LgColors.danger)
                            .frame(width: 8, height: 8)
                            .offset(x: -3, y: 3)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 收起聊天时的左下角漂浮聊天气泡（最多 3 条）

struct WatchPartyFloatingBubbles: View {
    let messages: [ChatDisplayMessage]

    var body: some View {
        if !messages.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(messages.suffix(3)) { msg in
                    HStack(spacing: 8) {
                        WatchPartyAvatarView(
                            userId: msg.fromUserId,
                            displayName: msg.fromName,
                            avatarUrl: msg.avatarUrl,
                            size: 22
                        )
                        (
                            Text("\(msg.fromName)：")
                                .foregroundColor(LgColors.tint)
                                .fontWeight(.semibold)
                            + Text(msg.text)
                                .foregroundColor(.white)
                        )
                        .font(.system(size: 13))
                        .lineLimit(2)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.58), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .frame(maxWidth: 290, alignment: .leading)
            .allowsHitTesting(false)
        }
    }
}

// MARK: - 播放器右侧房间聊天抽屉

struct WatchPartyChatPanel: View {
    let messages: [ChatDisplayMessage]
    var onSend: (String) -> Bool
    var onClose: () -> Void

    @State private var inputText: String = ""

    private func submit() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if onSend(String(trimmed.prefix(WatchRoomProtocol.maxChatLength))) {
            inputText = ""
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("房间聊天")
                    .lgTextStyle(LgType.headline)
                    .foregroundColor(.white)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 30, height: 30)
                        .background(Color.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider().background(Color.white.opacity(0.14))

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if messages.isEmpty {
                            Text("发条消息和大家聊聊吧")
                                .lgTextStyle(LgType.caption1)
                                .foregroundColor(LgColors.label2)
                                .padding(.vertical, 12)
                        } else {
                            ForEach(messages) { msg in
                                HStack(alignment: .top, spacing: 8) {
                                    WatchPartyAvatarView(
                                        userId: msg.fromUserId,
                                        displayName: msg.fromName,
                                        avatarUrl: msg.avatarUrl,
                                        size: 26
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(msg.fromName)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundColor(LgColors.tint)
                                            .lineLimit(1)
                                        Text(msg.text)
                                            .font(.system(size: 13))
                                            .foregroundColor(.white)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(8)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .id(msg.id)
                            }
                        }
                    }
                    .padding(12)
                }
                .onChange(of: messages.count) { _ in
                    if let lastId = messages.last?.id {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(lastId, anchor: .bottom)
                        }
                    }
                }
            }

            Divider().background(Color.white.opacity(0.14))

            HStack(spacing: 8) {
                TextField("说点什么...", text: $inputText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .submitLabel(.send)
                    .onSubmit { submit() }
                    .onChange(of: inputText) { val in
                        if val.count > WatchRoomProtocol.maxChatLength {
                            inputText = String(val.prefix(WatchRoomProtocol.maxChatLength))
                        }
                    }

                Button(action: submit) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(
                            inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? Color.white.opacity(0.12)
                                : LgColors.tint,
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(10)
        }
        .frame(width: 276)
        .background(Color(red: 0.09, green: 0.09, blue: 0.11).opacity(0.94))
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.white.opacity(0.12)).frame(width: 0.5)
        }
    }
}

// MARK: - 一起看成员弹窗

struct WatchPartyMembersSheet: View {
    let roomCode: String?
    let hostUserId: String?
    let youUserId: String?
    let members: [RoomMember]
    var onDismiss: () -> Void

    private var titleText: String {
        let codeSuffix = (roomCode?.isEmpty == false) ? " #\(roomCode!)" : ""
        return "一起看成员 (\(members.count))\(codeSuffix)"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LgColors.bg.ignoresSafeArea()
                if members.isEmpty {
                    Text("正在同步成员列表...")
                        .lgTextStyle(LgType.callout)
                        .foregroundColor(LgColors.label2)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(members) { member in
                                let isHost = (member.userId == hostUserId)
                                let isYou = (member.userId == youUserId)
                                HStack(spacing: 12) {
                                    WatchPartyAvatarView(
                                        userId: member.userId,
                                        displayName: member.name,
                                        avatarUrl: member.avatarUrl,
                                        size: 34
                                    )
                                    Text(isYou ? "\(member.name)（我）" : member.name)
                                        .lgTextStyle(isHost ? LgType.headline : LgType.body)
                                        .foregroundColor(LgColors.label)
                                        .lineLimit(1)
                                    Spacer()
                                    if isHost {
                                        Text("房主")
                                            .lgTextStyle(LgType.caption1)
                                            .foregroundColor(LgColors.tint)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(LgColors.tint.opacity(0.16), in: Capsule())
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .background(LgColors.bgElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle(titleText)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成", action: onDismiss)
                        .foregroundColor(LgColors.tint)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
