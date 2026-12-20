import Combine
import SwiftUI
import UIKit

/// 全局方向锁管理器（主界面永远锁定竖屏，仅在独立全屏播放器弹出期间允许横屏）。
final class LgOrientationManager {
    static var allowedOrientations: UIInterfaceOrientationMask = .portrait

    @MainActor
    static func currentOrientationLabel() -> String {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        if let ori = scene?.interfaceOrientation {
            if ori.isPortrait { return "portrait" }
            if ori.isLandscape { return "landscape" }
        }
        if let bounds = scene?.windows.first(where: { $0.isKeyWindow })?.bounds ?? scene?.windows.first?.bounds {
            return bounds.height >= bounds.width ? "portrait" : "landscape"
        }
        return "unknown"
    }

    @MainActor
    static func isCurrentlyPortrait() -> Bool {
        currentOrientationLabel() == "portrait"
    }

    /// S6：详情页/dismiss 后兜底复检，若允许竖屏但当前仍非竖屏，再次请求几何旋转到竖屏。
    @MainActor
    static func ensurePortraitIfNeeded(source: String) {
        guard allowedOrientations == .portrait else { return }
        guard !isCurrentlyPortrait() else { return }
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        E2ETraceBuffer.record("orient.ensurePortrait(\(source))")
        if #available(iOS 16.0, *) {
            scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { err in
                E2ETraceBuffer.record("orient.err(\(source),\(err.localizedDescription.prefix(32)))")
            }
        }
    }
}

/// AppDelegate 适配器：按 `LgOrientationManager.allowedOrientations` 严格控制方向，
/// 确保弹出/关闭横屏播放器时底层主界面不会旋转重排。
final class LgAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        LgOrientationManager.allowedOrientations
    }
}

/// 独立全屏播放器托管控制器（支持默认横屏进入，以及播放中一键切换横屏/竖屏）。
final class LandscapePlayerHostingController<Content: View>: UIHostingController<Content> {
    /// S6：退出播放器期间切换为 true，配合先切竖屏再 dismiss，避免系统拒绝竖屏几何更新。
    var isExitingToPortrait: Bool = false
    /// 用户在播放界面手动切换到竖屏播放模式。
    var isPortraitMode: Bool = false

    override init(rootView: Content) {
        super.init(rootView: rootView)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        (isExitingToPortrait || isPortraitMode) ? .portrait : .landscape
    }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        .landscapeRight
    }

    override var shouldAutorotate: Bool {
        true
    }

    override var prefersStatusBarHidden: Bool {
        true
    }

    override var prefersHomeIndicatorAutoHidden: Bool {
        true
    }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge {
        .bottom
    }
}

private final class OrientationTraceAnchorController: UIViewController {
    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        let label = size.width > size.height ? "landscape" : "portrait"
        E2ETraceBuffer.record("orient.begin(\(label))")
        coordinator.animate(alongsideTransition: nil) { _ in
            E2ETraceBuffer.record("orient.done(\(label))")
        }
    }
}

/// 通过 UIViewController.present(.fullScreen) 独立弹出横屏播放器，
/// 底层 SwiftUI NavigationStack 始终保持竖屏不重排。
struct PlayerFullScreenPresenter: UIViewControllerRepresentable {
    @ObservedObject var env: AppEnvironment

    func makeCoordinator() -> Coordinator {
        Coordinator(env: env)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        let anchor = OrientationTraceAnchorController()
        anchor.view.backgroundColor = .clear
        anchor.view.isUserInteractionEnabled = false
        context.coordinator.anchorVC = anchor
        return anchor
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        context.coordinator.anchorVC = uiViewController
        context.coordinator.sync(request: env.presentedPlayback, from: uiViewController)
    }

    @MainActor
    final class Coordinator {
        private weak var env: AppEnvironment?
        weak var anchorVC: UIViewController?
        private var cancellable: AnyCancellable?
        private var presentedRequestId: UUID? = nil
        private var presentedPlaySeq: Int = 0
        private weak var presentedVC: UIViewController? = nil
        private var isPresenting: Bool = false
        private var isDismissing: Bool = false
        private var pendingRequest: PlaybackLaunchRequest? = nil
        private var retryCount: Int = 0
        private var retryWorkItem: DispatchWorkItem? = nil

        init(env: AppEnvironment) {
            self.env = env
            self.cancellable = env.$presentedPlayback
                .receive(on: DispatchQueue.main)
                .sink { [weak self] request in
                    Task { @MainActor [weak self] in
                        guard let self, let anchor = self.anchorVC else { return }
                        self.sync(request: request, from: anchor)
                    }
                }
        }

        func sync(request: PlaybackLaunchRequest?, from anchor: UIViewController) {
            anchorVC = anchor
            if request != nil || presentedVC != nil || isDismissing || isPresenting {
                E2ETraceBuffer.record("sync(req=\(request?.itemId ?? "nil"),dis=\(isDismissing ? 1 : 0),pres=\(isPresenting ? 1 : 0),vc=\(presentedVC != nil ? 1 : 0))")
            }
            if let request {
                if presentedRequestId == request.id, (presentedVC != nil || isPresenting) {
                    return
                }
                if isDismissing {
                    E2ETraceBuffer.record("sync.deferPending(\(request.itemId))")
                    pendingRequest = request
                    return
                }
                if let existing = presentedVC {
                    cancelRetry()
                    isDismissing = true
                    pendingRequest = request
                    E2ETraceBuffer.record("sync.replaceExisting(\(request.itemId))")
                    existing.dismiss(animated: false) { [weak self] in
                        guard let self else { return }
                        E2ETraceBuffer.record("replaceDismissDone")
                        self.isDismissing = false
                        self.isPresenting = false
                        self.presentedVC = nil
                        self.presentedRequestId = nil
                        if let next = self.pendingRequest {
                            self.pendingRequest = nil
                            self.present(request: next, from: self.anchorVC ?? anchor)
                        }
                    }
                    return
                }
                present(request: request, from: anchor)
            } else {
                cancelRetry()
                pendingRequest = nil
                dismissIfNeeded(from: anchor)
            }
        }

        private func cancelRetry() {
            retryWorkItem?.cancel()
            retryWorkItem = nil
            retryCount = 0
        }

        private func scheduleRetry(request: PlaybackLaunchRequest, reason: String, from anchor: UIViewController) {
            retryWorkItem?.cancel()
            retryWorkItem = nil
            if pendingRequest?.id != request.id {
                retryCount = 0
            }
            pendingRequest = request
            retryCount += 1
            if retryCount > 5 {
                let failReason = reason
                cancelRetry()
                pendingRequest = nil
                E2ETraceBuffer.record("presentFail(\(failReason))")
                E2ETraceBuffer.recordPlayerDiag("[E2E] PRESENT_FAIL reason=\(failReason)")
                env?.presentedPlayback = nil
                showPresentFailureAlert(from: anchor)
                return
            }
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard let pending = self.pendingRequest, pending.id == request.id, !self.isDismissing else { return }
                    let targetAnchor = self.anchorVC ?? anchor
                    self.present(request: pending, from: targetAnchor)
                }
            }
            retryWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
        }

        private func showPresentFailureAlert(from anchor: UIViewController) {
            guard let host = topMostViewController(startingFrom: anchor), host.presentedViewController == nil else {
                return
            }
            let alert = UIAlertController(title: "提示", message: "播放器打开失败", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "确定", style: .default))
            host.present(alert, animated: true)
        }

        private func requestWindowOrientation(_ mask: UIInterfaceOrientationMask, on vc: UIViewController?) {
            let label = (mask == .portrait) ? "portrait" : "landscape"
            let scene = vc?.view.window?.windowScene
                ?? (UIApplication.shared.connectedScenes.first as? UIWindowScene)
            if let current = scene?.interfaceOrientation {
                let alreadyMatches = (mask == .portrait) ? current.isPortrait : current.isLandscape
                if alreadyMatches {
                    E2ETraceBuffer.record("orient.skip(\(label))")
                    return
                }
            }
            E2ETraceBuffer.record("orient.req(\(label))")
            if #available(iOS 16.0, *) {
                vc?.setNeedsUpdateOfSupportedInterfaceOrientations()
                scene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { err in
                    E2ETraceBuffer.record("orient.err(\(label),\(err.localizedDescription.prefix(32)))")
                }
            }
        }

        private func present(request: PlaybackLaunchRequest, from anchor: UIViewController) {
            if presentedRequestId == request.id, (presentedVC != nil || isPresenting) {
                return
            }
            guard let env else {
                E2ETraceBuffer.record("presentSkip.noEnv(\(request.itemId))")
                return
            }
            guard let host = topMostViewController(startingFrom: anchor) else {
                E2ETraceBuffer.record("presentSkip.noHost(\(request.itemId))")
                scheduleRetry(request: request, reason: "noHost", from: anchor)
                return
            }
            if host.presentedViewController != nil {
                E2ETraceBuffer.record("presentSkip.hostBusy(\(request.itemId))")
                scheduleRetry(request: request, reason: "hostBusy", from: anchor)
                return
            }

            cancelRetry()
            pendingRequest = nil
            isPresenting = true
            presentedRequestId = request.id
            presentedPlaySeq = request.e2ePlaySeq
            LgOrientationManager.allowedOrientations = .landscape

            let playerView = PlayerCoreScreen(
                apiClient: env.apiClient,
                sessionStore: env.sessionStore,
                itemId: request.itemId,
                title: request.title,
                resumeTicks: request.resumeTicks,
                e2ePlaySeq: request.e2ePlaySeq,
                tapUptime: request.tapUptime,
                createWatchRoom: request.createWatchRoom,
                joinWatchRoomCode: request.joinWatchRoomCode,
                initialPaused: request.initialPaused,
                initialSpeed: request.initialSpeed,
                onToggleOrientation: { [weak self] toPortrait in
                    guard let self,
                          let playerVC = self.presentedVC as? LandscapePlayerHostingController<PlayerCoreScreen>,
                          !self.isDismissing else { return }
                    playerVC.isPortraitMode = toPortrait
                    LgOrientationManager.allowedOrientations = toPortrait ? .portrait : .landscape
                    self.requestWindowOrientation(toPortrait ? .portrait : .landscapeRight, on: playerVC)
                },
                onBack: { [weak env] lastPositionSeconds in
                    env?.dismissPlayer(itemId: request.itemId, lastPositionSeconds: lastPositionSeconds)
                }
            )
            let vc = LandscapePlayerHostingController(rootView: playerView)
            vc.view.backgroundColor = .black
            presentedVC = vc

            let playSeq = request.e2ePlaySeq
            E2ETraceBuffer.record("presentStart(\(request.itemId))")
            host.present(vc, animated: false) { [weak self] in
                guard let self else { return }
                self.isPresenting = false
                E2ETraceBuffer.markPlayerStage(seq: playSeq, stage: .presentDone)
                E2ETraceBuffer.record("presentDone(\(request.itemId))")
                self.requestWindowOrientation(.landscapeRight, on: vc)
            }
        }

        private func dismissIfNeeded(from anchor: UIViewController) {
            guard let vc = presentedVC, !isDismissing else {
                return
            }
            let closingSeq = presentedPlaySeq
            E2ETraceBuffer.record("dismissStart")
            isDismissing = true
            isPresenting = false
            LgOrientationManager.allowedOrientations = .portrait
            if let playerVC = vc as? LandscapePlayerHostingController<PlayerCoreScreen> {
                playerVC.isExitingToPortrait = true
            }
            let presenter = vc.presentingViewController ?? anchor

            // S6：退出时先请求竖屏，等待方向真的变成竖屏（或 600ms 超时）后再 dismiss
            self.requestWindowOrientation(.portrait, on: vc)
            Task { @MainActor [weak self, weak vc, weak presenter] in
                let deadline = ProcessInfo.processInfo.systemUptime + 0.60
                while !LgOrientationManager.isCurrentlyPortrait() && ProcessInfo.processInfo.systemUptime < deadline {
                    try? await Task.sleep(nanoseconds: 30_000_000)
                }
                guard let self else { return }
                let finalizeDismiss: () -> Void = { [weak self, weak presenter] in
                    guard let self else { return }
                    E2ETraceBuffer.record("dismissCallback")
                    if let presenter {
                        self.requestWindowOrientation(.portrait, on: presenter)
                    }
                    LgOrientationManager.ensurePortraitIfNeeded(source: "dismissCallback")
                    // 等待一帧确认竖屏几何更新后再释放关闭状态
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self, weak presenter] in
                        guard let self else { return }
                        LgOrientationManager.ensurePortraitIfNeeded(source: "dismissSettled")
                        presenter?.view.setNeedsLayout()
                        presenter?.view.layoutIfNeeded()
                        self.isDismissing = false
                        self.presentedVC = nil
                        self.presentedRequestId = nil
                        self.presentedPlaySeq = 0
                        E2ETraceBuffer.markPlayerStage(seq: closingSeq, stage: .dismissDone)
                        E2ETraceBuffer.record("dismissFinished(pend=\(self.pendingRequest != nil ? 1 : 0))")
                        if let next = self.pendingRequest {
                            self.pendingRequest = nil
                            self.present(request: next, from: self.anchorVC ?? anchor)
                        }
                    }
                }
                if let vc, vc.presentingViewController != nil {
                    vc.dismiss(animated: true) {
                        finalizeDismiss()
                    }
                } else {
                    finalizeDismiss()
                }
            }
        }

        private func topMostViewController(startingFrom vc: UIViewController) -> UIViewController? {
            let rootFromAnchor = vc.view.window?.rootViewController
            let rootFromScene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first(where: { $0.isKeyWindow })?.rootViewController
                ?? UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .flatMap { $0.windows }
                    .first?.rootViewController
            var current: UIViewController? = rootFromAnchor ?? rootFromScene
            while let presented = current?.presentedViewController {
                if presented.isBeingDismissed { break }
                current = presented
            }
            return current
        }
    }
}
