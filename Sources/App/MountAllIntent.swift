#if os(iOS)
import AppIntents

/// Shared by the app and its widgets. It opens the app, which is the one that can connect.
struct MountAllIntent: AppIntent {
    static let title: LocalizedStringResource = "Mount all network folders"
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        #if !WIDGETS
        AppModel.shared.setAll(true)
        #endif
        return .result()
    }
}
#endif
