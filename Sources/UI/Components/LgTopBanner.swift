import SwiftUI

enum LgBannerTone {
    case info
    case success
    case warning
    case danger

    var dotColor: Color {
        switch self {
        case .info: return LgColors.tint
        case .success: return LgColors.success
        case .warning: return LgColors.warning
        case .danger: return LgColors.danger
        }
    }
}

struct LgBannerMessage: Equatable, Identifiable {
    let id: Int64
    let text: String
    let tone: LgBannerTone
    let durationMillis: Int64
}

/// 顶部横幅状态控制器（1:1 照抄安卓 LgTopBanner.kt，支持单测自动收回计时）。
@MainActor
final class LgBannerState: ObservableObject {
    static let defaultDurationMillis: Int64 = 2_000

    private let clockMillis: () -> Int64
    private var nextId: Int64 = 1
    private var dismissTask: Task<Void, Never>?

    @Published private(set) var current: LgBannerMessage?
    private(set) var shownAtMillis: Int64 = 0

    init(clockMillis: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.clockMillis = clockMillis
    }

    @discardableResult
    func show(
        _ text: String,
        tone: LgBannerTone = .info,
        durationMillis: Int64 = LgBannerState.defaultDurationMillis
    ) -> LgBannerMessage {
        let safeDuration = max(0, durationMillis)
        let message = LgBannerMessage(
            id: nextId,
            text: text,
            tone: tone,
            durationMillis: safeDuration
        )
        nextId += 1
        shownAtMillis = clockMillis()
        current = message

        dismissTask?.cancel()
        if safeDuration > 0 {
            let expectedId = message.id
            dismissTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(safeDuration) * 1_000_000)
                guard !Task.isCancelled else { return }
                self?.dismiss(expectedId: expectedId)
            }
        }
        return message
    }

    func dismiss(expectedId: Int64? = nil) {
        guard let active = current else { return }
        if expectedId == nil || active.id == expectedId {
            dismissTask?.cancel()
            dismissTask = nil
            current = nil
        }
    }

    func remainingAutoDismissMillis(nowMillis: Int64? = nil) -> Int64 {
        guard let active = current else { return 0 }
        let now = nowMillis ?? clockMillis()
        let elapsed = max(0, now - shownAtMillis)
        return max(0, active.durationMillis - elapsed)
    }

    @discardableResult
    func autoDismissIfExpired(nowMillis: Int64? = nil) -> Bool {
        guard let active = current else { return false }
        if remainingAutoDismissMillis(nowMillis: nowMillis) <= 0 {
            dismiss(expectedId: active.id)
            return true
        }
        return false
    }
}

struct LgTopBannerPill: View {
    let message: LgBannerMessage

    var body: some View {
        HStack(spacing: LgSpacing.s8) {
            Circle()
                .fill(message.tone.dotColor)
                .frame(width: LgSpacing.s8, height: LgSpacing.s8)
            Text(message.text)
                .lgTextStyle(LgType.footnote)
                .foregroundColor(LgColors.label)
                .lineLimit(2)
        }
        .padding(.horizontal, LgSpacing.s16)
        .padding(.vertical, LgSpacing.s8)
        .lgGlassSurface(
            shape: LgShapes.full,
            fillColor: LgColors.glassFillLight,
            borderColor: LgColors.glassBorderLight,
            useMaterial: true
        )
    }
}

struct LgTopBannerHost: View {
    @ObservedObject var state: LgBannerState
    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled

    var body: some View {
        VStack {
            if let active = state.current {
                LgTopBannerPill(message: active)
                    .padding(.top, LgSpacing.s8)
                    .padding(.horizontal, LgSpacing.pageHorizontal)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .animation(motionEnabled ? LgMotion.springStandard : LgMotion.fadeFast, value: state.current?.id)
    }
}
