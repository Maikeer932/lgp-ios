import Foundation
import Libmpv

enum MpvKitRuntime {
    static func clientAPIVersion() -> UInt64 {
        UInt64(mpv_client_api_version())
    }

    static func probeVersion() -> String? {
        guard let ctx = mpv_create() else {
            return nil
        }
        defer {
            mpv_terminate_destroy(ctx)
        }
        guard mpv_initialize(ctx) >= 0 else {
            return nil
        }
        guard let cString = mpv_get_property_string(ctx, "mpv-version") else {
            return nil
        }
        defer {
            mpv_free(cString)
        }
        let version = String(cString: cString).trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }
}
