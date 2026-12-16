import Foundation

// MARK: - 一起看协议与数据模型（1:1 对齐安卓 WatchRoomProtocol.kt & MemberSyncPolicy.kt）

struct LobbyRoomItem: Codable, Identifiable, Equatable, Sendable {
    var roomCode: String = ""
    var itemId: String = ""
    var hostUserId: String = ""
    var hostName: String = ""
    var avatarUrl: String? = nil
    var memberCount: Int = 0
    var positionSec: Double = 0.0
    var paused: Bool = false
    var speed: Double = 1.0
    var createdAtMs: Int64 = 0

    var id: String { roomCode }

    enum CodingKeys: String, CodingKey {
        case roomCode, itemId, hostUserId, hostName, avatarUrl, memberCount, positionSec, paused, speed, createdAtMs
    }

    init(
        roomCode: String = "",
        itemId: String = "",
        hostUserId: String = "",
        hostName: String = "",
        avatarUrl: String? = nil,
        memberCount: Int = 0,
        positionSec: Double = 0.0,
        paused: Bool = false,
        speed: Double = 1.0,
        createdAtMs: Int64 = 0
    ) {
        self.roomCode = roomCode
        self.itemId = itemId
        self.hostUserId = hostUserId
        self.hostName = hostName
        self.avatarUrl = avatarUrl
        self.memberCount = memberCount
        self.positionSec = positionSec
        self.paused = paused
        self.speed = speed
        self.createdAtMs = createdAtMs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roomCode = (try? c.decodeIfPresent(String.self, forKey: .roomCode)) ?? ""
        itemId = (try? c.decodeIfPresent(String.self, forKey: .itemId)) ?? ""
        hostUserId = (try? c.decodeIfPresent(String.self, forKey: .hostUserId)) ?? ""
        hostName = (try? c.decodeIfPresent(String.self, forKey: .hostName)) ?? ""
        avatarUrl = try? c.decodeIfPresent(String.self, forKey: .avatarUrl)
        memberCount = (try? c.decodeIfPresent(Int.self, forKey: .memberCount)) ?? 0
        positionSec = (try? c.decodeIfPresent(Double.self, forKey: .positionSec)) ?? 0.0
        paused = (try? c.decodeIfPresent(Bool.self, forKey: .paused)) ?? false
        speed = (try? c.decodeIfPresent(Double.self, forKey: .speed)) ?? 1.0
        createdAtMs = (try? c.decodeIfPresent(Int64.self, forKey: .createdAtMs)) ?? 0
    }
}

struct LobbyRoomsResponse: Codable, Sendable {
    var rooms: [LobbyRoomItem] = []

    enum CodingKeys: String, CodingKey { case rooms }

    init(rooms: [LobbyRoomItem] = []) {
        self.rooms = rooms
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rooms = (try? c.decodeIfPresent([LobbyRoomItem].self, forKey: .rooms)) ?? []
    }
}

struct RoomMember: Identifiable, Equatable, Sendable {
    let userId: String
    let name: String
    let avatarUrl: String?

    var id: String { userId }

    init(userId: String, name: String, avatarUrl: String? = nil) {
        self.userId = userId
        self.name = name
        self.avatarUrl = avatarUrl
    }
}

struct RoomPlaybackState: Equatable, Sendable {
    let itemId: String
    let positionSec: Double
    let paused: Bool
    let speed: Double
    let reason: String
    let ageMs: Int64
}

enum WatchServerEvent: Equatable, Sendable {
    case created(roomCode: String, you: RoomMember, hostUserId: String)
    case joined(roomCode: String, you: RoomMember, hostUserId: String, members: [RoomMember], state: RoomPlaybackState?)
    case state(RoomPlaybackState)
    case members(members: [RoomMember], hostUserId: String)
    case hostChanged(hostUserId: String, name: String, avatarUrl: String?)
    case chat(fromUserId: String, fromName: String, avatarUrl: String?, text: String, serverTimeMs: Int64)
    case error(code: String, message: String)
    case roomClosed(reason: String)
    case pong
    case unknown(String)
}

enum WatchRoomProtocol {
    static let maxChatLength = 200

    static func encodeCreate(
        itemId: String,
        positionSec: Double,
        paused: Bool,
        speed: Double
    ) -> String {
        encodeJSON([
            "type": "create",
            "itemId": itemId,
            "positionSec": sanitizePosition(positionSec),
            "paused": paused,
            "speed": sanitizeSpeed(speed),
        ])
    }

    static func encodeJoin(roomCode: String) -> String {
        encodeJSON([
            "type": "join",
            "roomCode": roomCode,
        ])
    }

    static func encodeState(
        itemId: String,
        positionSec: Double,
        paused: Bool,
        speed: Double,
        reason: String
    ) -> String {
        encodeJSON([
            "type": "state",
            "itemId": itemId,
            "positionSec": sanitizePosition(positionSec),
            "paused": paused,
            "speed": sanitizeSpeed(speed),
            "reason": reason,
        ])
    }

    static func encodeChat(text: String) -> String {
        encodeJSON([
            "type": "chat",
            "text": String(text.prefix(maxChatLength)),
        ])
    }

    static func encodeLeave() -> String {
        #"{"type":"leave"}"#
    }

    static func encodePing() -> String {
        #"{"type":"ping"}"#
    }

    static func parseServerMessage(_ rawJSON: String) -> WatchServerEvent? {
        guard let data = rawJSON.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let type = (obj["type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !type.isEmpty else { return nil }

        switch type {
        case "pong":
            return .pong
        case "created":
            guard let roomCode = str(obj, "roomCode"),
                  let you = parseMember(obj["you"] as? [String: Any]) else {
                return nil
            }
            let hostUserId = str(obj, "hostUserId") ?? you.userId
            return .created(roomCode: roomCode, you: you, hostUserId: hostUserId)
        case "joined":
            guard let roomCode = str(obj, "roomCode"),
                  let you = parseMember(obj["you"] as? [String: Any]) else {
                return nil
            }
            let hostUserId = str(obj, "hostUserId") ?? ""
            let members = parseMembers(obj)
            let state = (obj["state"] as? [String: Any]).flatMap { parseState($0) }
            return .joined(roomCode: roomCode, you: you, hostUserId: hostUserId, members: members, state: state)
        case "state":
            guard let st = parseState(obj) else { return nil }
            return .state(st)
        case "members":
            let members = parseMembers(obj)
            let hostUserId = str(obj, "hostUserId") ?? ""
            return .members(members: members, hostUserId: hostUserId)
        case "host_changed":
            guard let hostUserId = str(obj, "hostUserId") else { return nil }
            let name = str(obj, "name") ?? ""
            let avatarUrl = nonBlank(str(obj, "avatarUrl"))
            return .hostChanged(hostUserId: hostUserId, name: name, avatarUrl: avatarUrl)
        case "chat":
            let fromUserId = str(obj, "fromUserId") ?? ""
            let fromName = str(obj, "fromName") ?? ""
            let avatarUrl = nonBlank(str(obj, "avatarUrl"))
            guard let text = str(obj, "text") else { return nil }
            let serverTimeMs = int64Val(obj["serverTimeMs"]) ?? 0
            return .chat(
                fromUserId: fromUserId,
                fromName: fromName,
                avatarUrl: avatarUrl,
                text: text,
                serverTimeMs: serverTimeMs
            )
        case "error":
            let code = str(obj, "code") ?? ""
            let message = str(obj, "message") ?? ""
            return .error(code: code, message: message)
        case "room_closed":
            let reason = str(obj, "reason") ?? ""
            return .roomClosed(reason: reason)
        default:
            return .unknown(type)
        }
    }

    static func parseHttpErrorMessage(_ rawBody: String?, fallback: String = "暂时无法使用一起看") -> String {
        guard let rawBody, !rawBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let data = rawBody.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return fallback
        }
        if let m = nonBlank(str(obj, "message")) { return m }
        if let m = nonBlank(str(obj, "Message")) { return m }
        if let m = nonBlank(str(obj, "detail")) { return m }
        return fallback
    }

    private static func parseMember(_ obj: [String: Any]?) -> RoomMember? {
        guard let obj, let uid = str(obj, "userId"), !uid.isEmpty else { return nil }
        let rawName = str(obj, "name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = rawName.isEmpty ? String(uid.prefix(8)) : rawName
        let avatarUrl = nonBlank(str(obj, "avatarUrl"))
        return RoomMember(userId: uid, name: name, avatarUrl: avatarUrl)
    }

    private static func parseMembers(_ obj: [String: Any]) -> [RoomMember] {
        guard let arr = obj["members"] as? [[String: Any]] else { return [] }
        return arr.compactMap { parseMember($0) }
    }

    private static func parseState(_ obj: [String: Any]) -> RoomPlaybackState? {
        guard let itemId = str(obj, "itemId"),
              let pos = doubleVal(obj["positionSec"]),
              pos.isFinite, pos >= 0.0 else {
            return nil
        }
        let paused = boolVal(obj["paused"]) ?? false
        let rawSpeed = doubleVal(obj["speed"]) ?? 1.0
        let speed = (rawSpeed.isFinite && rawSpeed > 0.0 && rawSpeed <= 4.0) ? rawSpeed : 1.0
        let rawReason = str(obj, "reason")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let reason = rawReason.isEmpty ? "tick" : rawReason
        let ageMs = max(0, int64Val(obj["ageMs"]) ?? 0)
        return RoomPlaybackState(
            itemId: itemId,
            positionSec: pos,
            paused: paused,
            speed: speed,
            reason: reason,
            ageMs: ageMs
        )
    }

    private static func str(_ obj: [String: Any], _ key: String) -> String? {
        if let s = obj[key] as? String { return s }
        if let n = obj[key] as? NSNumber { return n.stringValue }
        return nil
    }

    private static func nonBlank(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    private static func doubleVal(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s) }
        return nil
    }

    private static func int64Val(_ raw: Any?) -> Int64? {
        if let i = raw as? Int64 { return i }
        if let i = raw as? Int { return Int64(i) }
        if let n = raw as? NSNumber { return n.int64Value }
        if let s = raw as? String { return Int64(s) }
        return nil
    }

    private static func boolVal(_ raw: Any?) -> Bool? {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.boolValue }
        if let s = raw as? String {
            switch s.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        }
        return nil
    }

    private static func sanitizePosition(_ pos: Double) -> Double {
        pos.isFinite ? min(max(pos, 0.0), 172_800.0) : 0.0
    }

    private static func sanitizeSpeed(_ spd: Double) -> Double {
        spd.isFinite ? min(max(spd, 0.25), 4.0) : 1.0
    }

    private static func encodeJSON(_ dict: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}

enum WatchRoomFormatter {
    static func formatLobbyProgress(
        positionSec: Double,
        durationSec: Double?,
        paused: Bool
    ) -> String {
        if paused { return "已暂停" }
        let posStr = TimeTicks.formatSeconds(Int64(max(0.0, positionSec)))
        if let dur = durationSec, dur.isFinite, dur > 0.0 {
            return "\(posStr) / \(TimeTicks.formatSeconds(Int64(dur)))"
        }
        return posStr
    }
}

// MARK: - 观众同步追帧策略（1:1 对齐安卓 MemberSyncPolicy.kt）

struct MemberSyncInput: Sendable {
    let remoteItemId: String
    let remotePositionSec: Double
    let remotePaused: Bool
    let remoteSpeed: Double
    let remoteAgeMs: Int64
    let stateReceivedAtMs: Int64
    let nowMs: Int64
    let localItemId: String
    let localPositionSec: Double
    let localPaused: Bool
    let localSpeed: Double
    let firstFrameRendered: Bool
    let isBuffering: Bool
    let lastSeekAtMs: Int64
}

struct MemberSyncAction: Equatable, Sendable {
    let switchToItemId: String?
    let targetPositionSec: Double
    let setPaused: Bool?
    let setSpeed: Double?
    let seekToSec: Double?
}

enum MemberSyncPolicy {
    static let seekDriftThresholdSec: Double = 2.0
    static let seekCooldownMs: Int64 = 3_000
    static let speedEpsilon: Double = 0.01

    static func computeExpectedPositionSec(
        remotePositionSec: Double,
        remotePaused: Bool,
        remoteSpeed: Double,
        remoteAgeMs: Int64,
        stateReceivedAtMs: Int64,
        nowMs: Int64
    ) -> Double {
        let basePos = remotePositionSec.isFinite ? max(0.0, remotePositionSec) : 0.0
        if remotePaused { return basePos }
        let speed = (remoteSpeed.isFinite && remoteSpeed > 0.0) ? remoteSpeed : 1.0
        let localElapsedMs = max(0, nowMs - stateReceivedAtMs)
        let totalElapsedSec = Double(localElapsedMs + max(0, remoteAgeMs)) / 1000.0
        return max(0.0, basePos + totalElapsedSec * speed)
    }

    static func evaluate(_ input: MemberSyncInput) -> MemberSyncAction {
        let expectedPos = computeExpectedPositionSec(
            remotePositionSec: input.remotePositionSec,
            remotePaused: input.remotePaused,
            remoteSpeed: input.remoteSpeed,
            remoteAgeMs: input.remoteAgeMs,
            stateReceivedAtMs: input.stateReceivedAtMs,
            nowMs: input.nowMs
        )

        // 1. 切片优先级最高
        if !input.remoteItemId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            input.remoteItemId != input.localItemId {
            return MemberSyncAction(
                switchToItemId: input.remoteItemId,
                targetPositionSec: expectedPos,
                setPaused: input.remotePaused,
                setSpeed: input.remoteSpeed,
                seekToSec: nil
            )
        }

        // 2. 暂停与倍速跟随房主
        let pauseChange: Bool? = (input.remotePaused != input.localPaused) ? input.remotePaused : nil
        let speedChange: Double? = (abs(input.remoteSpeed - input.localSpeed) > speedEpsilon) ? input.remoteSpeed : nil

        // 3. 位置漂移追帧（> 2.0s，冷却 3s，首帧前与缓冲中抑制）
        let canSeek = input.firstFrameRendered &&
            !input.isBuffering &&
            (input.lastSeekAtMs <= 0 || (input.nowMs - input.lastSeekAtMs) >= seekCooldownMs)

        let seekTarget: Double? = (canSeek && abs(input.localPositionSec - expectedPos) > seekDriftThresholdSec)
            ? expectedPos
            : nil

        return MemberSyncAction(
            switchToItemId: nil,
            targetPositionSec: expectedPos,
            setPaused: pauseChange,
            setSpeed: speedChange,
            seekToSec: seekTarget
        )
    }
}
