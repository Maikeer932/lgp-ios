import Foundation

// MARK: - 一起看 WebSocket 同步客户端（1:1 对齐安卓 WatchRoomClient.kt）

enum WatchRoomConnectionState: String, Equatable, Sendable {
    case idle
    case connecting
    case connected
    case reconnecting
    case closed
}

struct ChatDisplayMessage: Identifiable, Equatable, Sendable {
    let id: Int64
    let fromUserId: String
    let fromName: String
    let avatarUrl: String?
    let text: String
    let receivedAtMs: Int64
}

struct WatchRoomSnapshot: Equatable, Sendable {
    var connectionState: WatchRoomConnectionState = .idle
    var roomCode: String? = nil
    var you: RoomMember? = nil
    var hostUserId: String? = nil
    var members: [RoomMember] = []
    var latestState: RoomPlaybackState? = nil
    var latestStateReceivedAtMs: Int64 = 0
    var latestStateSeq: Int64 = 0

    var isHost: Bool {
        guard let h = hostUserId, !h.isEmpty, let y = you?.userId else { return false }
        return y == h
    }

    var onlineCount: Int {
        max(members.count, roomCode != nil ? 1 : 0)
    }
}

enum WatchRoomUiEvent: Sendable {
    case chatReceived(ChatDisplayMessage)
    case hostBecameSelf
    case hostChanged(newHostName: String)
    case replaced
    case roomClosed(reason: String)
    case accessDenied(code: String, message: String, upgradeRequired: Bool)
    case serverError(code: String, message: String)
}

@MainActor
final class WatchRoomClient: ObservableObject {
    static let wsURLString = "wss://jf.dqx99999.shop/lgroom/ws"
    private static let pingIntervalNs: UInt64 = 15_000_000_000
    private static let backoffDelaysNs: [UInt64] = [
        1_000_000_000,
        2_000_000_000,
        4_000_000_000,
        8_000_000_000,
    ]

    @Published private(set) var snapshot = WatchRoomSnapshot()
    var onEvent: ((WatchRoomUiEvent) -> Void)?

    private let tokenProvider: () -> String
    private let authHeaderProvider: () -> String
    private let appVersionCode: String
    private let wsURLString: String

    private var urlSession: URLSession?
    private var delegateProxy: WsDelegateProxy?
    private var wsTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?

    private var closedManually = false
    private var desiredRoomCode: String?
    private var pendingCreatePayload: String?
    private var reconnectAttempt = 0
    private var chatSeq: Int64 = 0
    private var connectionGen: UInt64 = 0

    init(
        tokenProvider: @escaping () -> String,
        authHeaderProvider: @escaping () -> String,
        appVersionCode: String,
        wsURLString: String = WatchRoomClient.wsURLString
    ) {
        self.tokenProvider = tokenProvider
        self.authHeaderProvider = authHeaderProvider
        self.appVersionCode = appVersionCode
        self.wsURLString = wsURLString
    }

    func connectAndCreate(
        itemId: String,
        positionSec: Double,
        paused: Bool,
        speed: Double
    ) {
        closedManually = false
        desiredRoomCode = nil
        pendingCreatePayload = WatchRoomProtocol.encodeCreate(
            itemId: itemId,
            positionSec: positionSec,
            paused: paused,
            speed: speed
        )
        reconnectAttempt = 0
        openSocket(isReconnect: false)
    }

    func connectAndJoin(roomCode: String) {
        closedManually = false
        desiredRoomCode = roomCode
        pendingCreatePayload = nil
        reconnectAttempt = 0
        openSocket(isReconnect: false)
    }

    func sendState(
        itemId: String,
        positionSec: Double,
        paused: Bool,
        speed: Double,
        reason: String
    ) {
        guard let ws = wsTask, !closedManually else { return }
        let payload = WatchRoomProtocol.encodeState(
            itemId: itemId,
            positionSec: positionSec,
            paused: paused,
            speed: speed,
            reason: reason
        )
        ws.send(.string(payload)) { _ in }
    }

    @discardableResult
    func sendChat(_ text: String) -> Bool {
        let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(WatchRoomProtocol.maxChatLength))
        guard !trimmed.isEmpty, let ws = wsTask, !closedManually else { return false }
        let gen = connectionGen
        let payload = WatchRoomProtocol.encodeChat(text: trimmed)
        ws.send(.string(payload)) { [weak self] err in
            if err != nil {
                Task { @MainActor [weak self] in
                    guard let self, !self.closedManually, gen == self.connectionGen else { return }
                    self.onEvent?(.serverError(code: "send_failed", message: "消息发送失败，正在重连..."))
                    self.handleDisconnected(gen: gen, httpStatus: nil, bodyText: nil)
                }
            }
        }
        return true
    }

    func leaveAndClose() {
        guard !closedManually else { return }
        closedManually = true
        let ws = wsTask
        cleanupCurrentSocket()
        if let ws {
            ws.send(.string(WatchRoomProtocol.encodeLeave())) { _ in
                ws.cancel(with: .normalClosure, reason: nil)
            }
        }
        snapshot.connectionState = .closed
        urlSession?.invalidateAndCancel()
        urlSession = nil
        delegateProxy = nil
    }

    func closeWithoutLeave() {
        guard !closedManually else { return }
        closedManually = true
        let ws = wsTask
        cleanupCurrentSocket()
        ws?.cancel(with: .normalClosure, reason: nil)
        snapshot.connectionState = .closed
        urlSession?.invalidateAndCancel()
        urlSession = nil
        delegateProxy = nil
    }

    private func cleanupCurrentSocket() {
        connectionGen &+= 1
        pingTask?.cancel()
        pingTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        wsTask = nil
    }

    private func openSocket(isReconnect: Bool) {
        guard !closedManually else { return }
        let token = tokenProvider().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            onEvent?(.serverError(code: "bad_token", message: "登录状态已失效"))
            return
        }
        guard let url = URL(string: wsURLString) else {
            onEvent?(.serverError(code: "bad_url", message: "一起看地址无效"))
            return
        }

        cleanupCurrentSocket()
        let gen = connectionGen
        snapshot.connectionState = isReconnect ? .reconnecting : .connecting

        if urlSession == nil {
            let proxy = WsDelegateProxy()
            proxy.onOpen = { [weak self] taskGen in
                Task { @MainActor [weak self] in
                    self?.handleOpen(gen: taskGen)
                }
            }
            proxy.onClose = { [weak self] taskGen, _ in
                Task { @MainActor [weak self] in
                    self?.handleDisconnected(gen: taskGen, httpStatus: nil, bodyText: nil)
                }
            }
            proxy.onCompleteWithError = { [weak self] taskGen, httpStatus, bodyText in
                Task { @MainActor [weak self] in
                    self?.handleDisconnected(gen: taskGen, httpStatus: httpStatus, bodyText: bodyText)
                }
            }
            let cfg = URLSessionConfiguration.ephemeral
            // WebSocket 长连接绝不能设短 request timeout（20s 会被系统直接掐断），对齐安卓 readTimeout=0
            cfg.timeoutIntervalForRequest = 86_400
            cfg.timeoutIntervalForResource = 0
            cfg.waitsForConnectivity = false
            delegateProxy = proxy
            urlSession = URLSession(configuration: cfg, delegate: proxy, delegateQueue: nil)
        }

        var req = URLRequest(url: url)
        req.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        req.setValue(authHeaderProvider(), forHTTPHeaderField: "X-Emby-Authorization")
        req.setValue(appVersionCode, forHTTPHeaderField: "X-LG-App-Version")

        guard let session = urlSession else { return }
        let task = session.webSocketTask(with: req)
        delegateProxy?.register(task: task, gen: gen)
        wsTask = task
        task.resume()
    }

    private func handleOpen(gen: UInt64) {
        guard !closedManually, gen == connectionGen, let ws = wsTask else { return }
        reconnectAttempt = 0
        snapshot.connectionState = .connected

        if let code = desiredRoomCode, !code.isEmpty {
            ws.send(.string(WatchRoomProtocol.encodeJoin(roomCode: code))) { _ in }
        } else if let createPayload = pendingCreatePayload {
            ws.send(.string(createPayload)) { _ in }
        }

        startReceiveLoop(ws: ws, gen: gen)
        startPingLoop(ws: ws, gen: gen)
    }

    private func startReceiveLoop(ws: URLSessionWebSocketTask, gen: UInt64) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let msg = try await ws.receive()
                    guard !Task.isCancelled else { break }
                    let rawText: String?
                    switch msg {
                    case let .string(s):
                        rawText = s
                    case let .data(d):
                        rawText = String(data: d, encoding: .utf8)
                    @unknown default:
                        rawText = nil
                    }
                    if let rawText, let event = WatchRoomProtocol.parseServerMessage(rawText) {
                        await MainActor.run { [weak self] in
                            guard let self, !self.closedManually, gen == self.connectionGen else { return }
                            self.handleServerEvent(event)
                        }
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self, !self.closedManually, gen == self.connectionGen else { return }
                        let httpStatus = (ws.response as? HTTPURLResponse)?.statusCode
                        self.handleDisconnected(gen: gen, httpStatus: httpStatus, bodyText: nil)
                    }
                    break
                }
            }
        }
    }

    private func startPingLoop(ws: URLSessionWebSocketTask, gen: UInt64) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.pingIntervalNs)
                guard !Task.isCancelled else { break }
                let stillActive = await MainActor.run { [weak self] () -> Bool in
                    guard let self, !self.closedManually, gen == self.connectionGen, self.wsTask === ws else {
                        return false
                    }
                    ws.send(.string(WatchRoomProtocol.encodePing())) { _ in }
                    ws.sendPing { _ in }
                    return true
                }
                if !stillActive { break }
            }
        }
    }

    private func handleDisconnected(gen: UInt64, httpStatus: Int?, bodyText: String?) {
        guard !closedManually, gen == connectionGen else { return }
        // 立刻递增 connectionGen，防止 receive() 报错与 didCompleteWithError 双重触发重连
        connectionGen &+= 1
        wsTask = nil
        pingTask?.cancel()
        pingTask = nil
        receiveTask?.cancel()
        receiveTask = nil

        if httpStatus == 401 {
            onEvent?(.serverError(code: "bad_token", message: "登录状态已失效，请重新登录"))
            closeWithoutLeave()
            return
        }
        if httpStatus == 403 || httpStatus == 426 {
            let msg = WatchRoomProtocol.parseHttpErrorMessage(bodyText, fallback: "暂时无法使用一起看")
            let code = (httpStatus == 426) ? "upgrade_required" : "not_entitled"
            onEvent?(.accessDenied(code: code, message: msg, upgradeRequired: httpStatus == 426))
            closeWithoutLeave()
            return
        }
        if httpStatus == 503 {
            onEvent?(.serverError(code: "auth_unavailable", message: "服务器忙，正在重试..."))
        }
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard !closedManually else { return }
        reconnectTask?.cancel()
        let idx = min(reconnectAttempt, Self.backoffDelaysNs.count - 1)
        let delayNs = Self.backoffDelaysNs[idx]
        reconnectAttempt = min(reconnectAttempt + 1, Self.backoffDelaysNs.count - 1)
        snapshot.connectionState = .reconnecting
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !self.closedManually else { return }
                self.openSocket(isReconnect: true)
            }
        }
    }

    private func handleServerEvent(_ event: WatchServerEvent) {
        let nowMs = Int64((ProcessInfo.processInfo.systemUptime * 1000.0).rounded())
        switch event {
        case let .created(roomCode, you, hostUserId):
            desiredRoomCode = roomCode
            pendingCreatePayload = nil
            snapshot.roomCode = roomCode
            snapshot.you = you
            snapshot.hostUserId = hostUserId
            snapshot.members = [you]
        case let .joined(roomCode, you, hostUserId, members, state):
            desiredRoomCode = roomCode
            pendingCreatePayload = nil
            snapshot.roomCode = roomCode
            snapshot.you = you
            snapshot.hostUserId = hostUserId
            snapshot.members = members
            if let state {
                snapshot.latestState = state
                snapshot.latestStateReceivedAtMs = nowMs
                snapshot.latestStateSeq += 1
            }
        case let .state(st):
            snapshot.latestState = st
            snapshot.latestStateReceivedAtMs = nowMs
            snapshot.latestStateSeq += 1
        case let .members(members, hostUserId):
            snapshot.members = members
            if !hostUserId.isEmpty {
                snapshot.hostUserId = hostUserId
            }
        case let .hostChanged(hostUserId, name, _):
            let myId = snapshot.you?.userId
            let wasHost = snapshot.isHost
            snapshot.hostUserId = hostUserId
            if !wasHost, let myId, myId == hostUserId {
                onEvent?(.hostBecameSelf)
            } else if !name.isEmpty {
                onEvent?(.hostChanged(newHostName: name))
            }
        case let .chat(fromUserId, fromName, avatarUrl, text, _):
            chatSeq += 1
            let msg = ChatDisplayMessage(
                id: chatSeq,
                fromUserId: fromUserId,
                fromName: fromName,
                avatarUrl: avatarUrl,
                text: text,
                receivedAtMs: nowMs
            )
            onEvent?(.chatReceived(msg))
        case let .error(code, message):
            if code == "replaced" {
                onEvent?(.replaced)
                closeWithoutLeave()
            } else if code == "not_entitled" || code == "upgrade_required" {
                onEvent?(.accessDenied(
                    code: code,
                    message: message.isEmpty ? "暂时无法使用一起看" : message,
                    upgradeRequired: code == "upgrade_required"
                ))
                closeWithoutLeave()
            } else if code == "room_not_found" {
                onEvent?(.serverError(code: code, message: message.isEmpty ? "房间不存在或已解散" : message))
                closeWithoutLeave()
            } else {
                onEvent?(.serverError(code: code, message: message.isEmpty ? "操作失败" : message))
            }
        case let .roomClosed(reason):
            onEvent?(.roomClosed(reason: reason))
            closeWithoutLeave()
        case .pong, .unknown:
            break
        }
    }
}

private final class WsDelegateProxy: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var taskGenMap: [ObjectIdentifier: UInt64] = [:]
    var onOpen: ((UInt64) -> Void)?
    var onClose: ((UInt64, URLSessionWebSocketTask.CloseCode) -> Void)?
    var onCompleteWithError: ((UInt64, Int?, String?) -> Void)?

    func register(task: URLSessionTask, gen: UInt64) {
        lock.lock()
        taskGenMap[ObjectIdentifier(task)] = gen
        lock.unlock()
    }

    private func genFor(_ task: URLSessionTask) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return taskGenMap[ObjectIdentifier(task)]
    }

    private func removeGenFor(_ task: URLSessionTask) -> UInt64? {
        lock.lock()
        defer { lock.unlock() }
        return taskGenMap.removeValue(forKey: ObjectIdentifier(task))
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        if let g = genFor(webSocketTask) {
            onOpen?(g)
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        if let g = removeGenFor(webSocketTask) {
            onClose?(g, closeCode)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let g = removeGenFor(task) {
            let status = (task.response as? HTTPURLResponse)?.statusCode
            onCompleteWithError?(g, status, nil)
        }
    }
}
