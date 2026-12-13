import Foundation
import SwiftUI

@main
struct LiuguangPlayerApp: App {
    private let snapshotScene: SnapshotScene?
    @StateObject private var appEnv: AppEnvironment

    init() {
        let scene = SnapshotRouter.resolveLaunchScene()
        self.snapshotScene = scene
        let resetForE2E = CommandLine.arguments.contains("-e2e-reset")
            || ProcessInfo.processInfo.environment["LG_E2E_RESET"] == "1"
        _appEnv = StateObject(wrappedValue: AppEnvironment(resetForE2E: resetForE2E))

        #if DEBUG
        let shouldProbeMpv = true
        #else
        let shouldProbeMpv = (scene != nil)
        #endif

        if shouldProbeMpv {
            let version = MpvKitRuntime.probeVersion() ?? "<unavailable>"
            NSLog("[LGplayer] libmpv version=%@ api=0x%llx", version, MpvKitRuntime.clientAPIVersion())
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let scene = snapshotScene {
                    SnapshotRouter.view(for: scene)
                } else {
                    AppRootView(env: appEnv)
                }
            }
            .preferredColorScheme(.dark)
        }
    }
}
