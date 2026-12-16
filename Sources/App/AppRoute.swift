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

/// 隐藏系统 NavigationBar 后恢复 iOS 原生左边缘右滑跟手返回。
struct InteractivePopGestureEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> PopEnablerController {
        PopEnablerController()
    }

    func updateUIViewController(_ uiViewController: PopEnablerController, context: Context) {}

    final class PopEnablerController: UIViewController, UIGestureRecognizerDelegate {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enablePopGesture()
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            enablePopGesture()
        }

        private func enablePopGesture() {
            guard let nav = navigationController else { return }
            nav.interactivePopGestureRecognizer?.isEnabled = true
            nav.interactivePopGestureRecognizer?.delegate = self
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let nav = navigationController else { return false }
            return nav.viewControllers.count > 1 && nav.transitionCoordinator == nil
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            otherGestureRecognizer is UIPanGestureRecognizer
        }
    }
}

extension View {
    func lgHideNavBarWithSwipeBack() -> some View {
        self
            .toolbar(.hidden, for: .navigationBar)
            .background(InteractivePopGestureEnabler())
    }
}
