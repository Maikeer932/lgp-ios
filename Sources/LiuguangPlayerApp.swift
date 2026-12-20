import Foundation
import SwiftUI

@main
struct LiuguangPlayerApp: App {
    @UIApplicationDelegateAdaptor(LgAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    private let snapshotScene: SnapshotScene?
    private let isSnapshotTour: Bool
    @StateObject private var appEnv: AppEnvironment

    init() {
        let tourMode = CommandLine.arguments.contains("-ui-snapshot-tour")
            || ProcessInfo.processInfo.environment["LG_UI_SNAPSHOT_TOUR"] == "1"
        self.isSnapshotTour = tourMode
        let scene = tourMode ? nil : SnapshotRouter.resolveLaunchScene()
        self.snapshotScene = scene
        let resetForE2E = CommandLine.arguments.contains("-e2e-reset")
            || ProcessInfo.processInfo.environment["LG_E2E_RESET"] == "1"
        LgVideoToolboxProbe.prepareOnce()
        Task.detached(priority: .utility) {
            _ = await LocalStreamProxy.shared.ensureListening()
        }
        LgCrashAndSessionMonitor.shared.installIfNeeded(suppressAlert: resetForE2E || tourMode || scene != nil)
        _appEnv = StateObject(wrappedValue: AppEnvironment(resetForE2E: resetForE2E))

        #if DEBUG
        let shouldProbeMpv = true
        #else
        let shouldProbeMpv = (scene != nil || tourMode)
        #endif

        if shouldProbeMpv {
            let version = MpvKitRuntime.probeVersion() ?? "<unavailable>"
            NSLog("[LGplayer] libmpv version=%@ api=0x%llx", version, MpvKitRuntime.clientAPIVersion())
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if isSnapshotTour {
                    SnapshotTourRootView()
                } else if let scene = snapshotScene {
                    SnapshotRouter.view(for: scene)
                } else {
                    AppRootView(env: appEnv)
                }
            }
            .preferredColorScheme(appEnv.preferredColorScheme)
            .onAppear {
                appEnv.applyWindowInterfaceStyle(appEnv.appearanceMode)
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .active {
                    LocalStreamProxy.shared.ensureListeningOnForeground()
                    if appEnv.enteredMainShell {
                        Task {
                            await appEnv.homeViewModel.probeForLibraryChangesIfNeeded()
                        }
                    }
                }
            }
        }
    }
}
