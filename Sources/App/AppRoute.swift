import ObjectiveC
import SwiftUI
import UIKit

enum LgBottomTab: String, CaseIterable, Identifiable {
    case home
    case rooms
    case settings

    var id: String { rawValue }

    var barItem: LgBottomBarItem {
        switch self {
        case .home:
            return LgBottomBarItem(id: rawValue, label: "首页", outlineSystemName: "house", filledSystemName: "house.fill")
        case .rooms:
            return LgBottomBarItem(id: rawValue, label: "房间", outlineSystemName: "person.2", filledSystemName: "person.2.fill")
        case .settings:
            return LgBottomBarItem(id: rawValue, label: "设置", outlineSystemName: "gearshape", filledSystemName: "gearshape.fill")
        }
    }
}

/// 列表页带给详情/番剧页的轻量预览，实现首帧零空白立刻出图。
struct EmbyItemPreview: Hashable, Sendable {
    let id: String
    let name: String
    let type: String
    let productionYear: Int?
    let communityRating: Double?
    let runTimeTicks: Int64?
    let playbackPositionTicks: Int64
    let isFavorite: Bool
    let isPlayed: Bool
    let primaryImageTag: String?
    let primaryImageAspectRatio: Double?
    let backdropTag: String?
    let seriesId: String?

    init(item: EmbyItem) {
        self.id = item.id
        self.name = item.name
        self.type = item.type
        self.productionYear = item.productionYear
        self.communityRating = item.communityRating
        self.runTimeTicks = item.runTimeTicks
        self.playbackPositionTicks = item.userData?.playbackPositionTicks ?? 0
        self.isFavorite = item.userData?.isFavorite ?? false
        self.isPlayed = item.userData?.played ?? false
        self.primaryImageTag = item.imageTags["Primary"] ?? item.imageTags["Thumb"]
        self.primaryImageAspectRatio = item.primaryImageAspectRatio
        self.backdropTag = item.backdropImageTags.first
        self.seriesId = item.seriesId
    }
}

/// 播放器独立全屏弹出请求（不进 NavigationStack，由 AppEnvironment + PlayerFullScreenPresenter 统一驱动）。
struct PlaybackLaunchRequest: Identifiable, Equatable {
    let tapUptime = ProcessInfo.processInfo.systemUptime
    let id = UUID()
    let itemId: String
    let title: String
    let resumeTicks: Int64
    let seriesId: String?
    var e2ePlaySeq: Int = 0
    var createWatchRoom: Bool = false
    var joinWatchRoomCode: String? = nil
    var initialPaused: Bool = false
    var initialSpeed: Double = 1.0
}

/// 全量导航路由表（对齐安卓 MainActivity.kt AppNavHost & 任务单 §2）。
enum AppRoute: Hashable {
    case login(serverId: String?)
    case addServer
    case manageServers
    case search
    case allLibraries
    case favorites
    case category(viewId: String, title: String, listMode: String, initialLandscape: Bool)
    case series(seriesId: String, preview: EmbyItemPreview?)
    case detail(itemId: String, preview: EmbyItemPreview?)
    case person(personId: String, name: String)
}

private var kFullScreenPopKey: UInt8 = 0

/// 隐藏系统 NavigationBar 后支持：
/// 1. 全屏任意位置右滑跟手返回（复用系统原生 handleNavigationTransition，横向滚动容器未到左端时自动让路）；
/// 2. 页面处于顶部时向下拉触发返回（自动避开带 UIRefreshControl 下拉刷新的页面）。
struct InteractivePopGestureEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> PopEnablerController {
        PopEnablerController()
    }

    func updateUIViewController(_ uiViewController: PopEnablerController, context: Context) {}

    final class PopEnablerController: UIViewController, UIGestureRecognizerDelegate {
        private lazy var pullDownPopRecognizer: UIPanGestureRecognizer = {
            let p = UIPanGestureRecognizer(target: self, action: #selector(handlePullDownPop(_:)))
            p.delegate = self
            p.cancelsTouchesInView = false
            return p
        }()
        private var pullStartedAtTop: Bool = false
        private var pullHasRefreshControl: Bool = false
        private weak var pullHostView: UIView?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enablePopGestures()
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            enablePopGestures()
        }

        private func enablePopGestures() {
            guard let nav = navigationController else { return }
            installFullScreenSwipeBack(on: nav)
            if let host = parent?.view, pullHostView !== host {
                pullHostView?.removeGestureRecognizer(pullDownPopRecognizer)
                host.addGestureRecognizer(pullDownPopRecognizer)
                pullHostView = host
            }
        }

        private func installFullScreenSwipeBack(on nav: UINavigationController) {
            if let existing = objc_getAssociatedObject(nav, &kFullScreenPopKey) as? FullScreenPopBridge {
                existing.rebind(to: nav)
                return
            }
            let bridge = FullScreenPopBridge(nav: nav)
            objc_setAssociatedObject(nav, &kFullScreenPopKey, bridge, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }

        @objc private func handlePullDownPop(_ gr: UIPanGestureRecognizer) {
            guard let nav = navigationController, nav.viewControllers.count > 1, nav.transitionCoordinator == nil else {
                return
            }
            guard let host = pullHostView else { return }
            switch gr.state {
            case .began:
                let sv = findVerticalScrollView(in: host)
                pullHasRefreshControl = (sv?.refreshControl != nil)
                if let sv {
                    let topOffset = sv.contentOffset.y + sv.adjustedContentInset.top
                    pullStartedAtTop = topOffset <= 4.0
                } else {
                    pullStartedAtTop = true
                }
            case .ended:
                guard pullStartedAtTop, !pullHasRefreshControl else { return }
                let t = gr.translation(in: host)
                let v = gr.velocity(in: host)
                let verticalDominant = t.y > 0 && abs(t.y) > abs(t.x) * 1.35
                let passedThreshold = t.y > 105 || (t.y > 72 && v.y > 650)
                if verticalDominant && passedThreshold {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    nav.popViewController(animated: true)
                }
                pullStartedAtTop = false
            case .cancelled, .failed:
                pullStartedAtTop = false
            default:
                break
            }
        }

        private func findVerticalScrollView(in root: UIView) -> UIScrollView? {
            if let sv = root as? UIScrollView,
               sv.isScrollEnabled,
               sv.bounds.height > 120,
               sv.contentSize.height >= sv.bounds.height * 0.7 || sv.alwaysBounceVertical {
                return sv
            }
            for sub in root.subviews {
                if let found = findVerticalScrollView(in: sub) {
                    return found
                }
            }
            return nil
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            gestureRecognizer === pullDownPopRecognizer
        }

        deinit {
            pullHostView?.removeGestureRecognizer(pullDownPopRecognizer)
        }
    }
}

private final class FullScreenPopBridge: NSObject, UIGestureRecognizerDelegate {
    private weak var nav: UINavigationController?
    private var fullScreenPan: UIPanGestureRecognizer?

    init(nav: UINavigationController) {
        super.init()
        rebind(to: nav)
    }

    func rebind(to nav: UINavigationController) {
        self.nav = nav
        guard let edgePop = nav.interactivePopGestureRecognizer else { return }
        if fullScreenPan == nil,
           let targets = edgePop.value(forKey: "_targets") as? [NSObject],
           let internalTarget = targets.first?.value(forKey: "target") {
            let pan = UIPanGestureRecognizer(
                target: internalTarget,
                action: Selector(("handleNavigationTransition:"))
            )
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            nav.view.addGestureRecognizer(pan)
            fullScreenPan = pan
            edgePop.isEnabled = false
        } else if fullScreenPan == nil {
            edgePop.isEnabled = true
            edgePop.delegate = self
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let nav, nav.viewControllers.count > 1, nav.transitionCoordinator == nil else {
            return false
        }
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return true
        }
        let t = pan.translation(in: nav.view)
        guard t.x > 0 && abs(t.x) > abs(t.y) * 1.15 else {
            return false
        }
        let loc = pan.location(in: nav.view)
        if let hit = nav.view.hitTest(loc, with: nil),
           hasActiveHorizontalScrollView(startingFrom: hit, stopAt: nav.view) {
            return false
        }
        return true
    }

    private func hasActiveHorizontalScrollView(startingFrom view: UIView, stopAt root: UIView) -> Bool {
        var cur: UIView? = view
        while let v = cur, v !== root {
            if let sv = v as? UIScrollView,
               sv.isScrollEnabled,
               sv.contentSize.width > sv.bounds.width + 2,
               sv.contentOffset.x > 2 {
                return true
            }
            cur = v.superview
        }
        return false
    }
}

extension View {
    func lgHideNavBarWithSwipeBack() -> some View {
        self
            .toolbar(.hidden, for: .navigationBar)
            .background(InteractivePopGestureEnabler())
    }
}
