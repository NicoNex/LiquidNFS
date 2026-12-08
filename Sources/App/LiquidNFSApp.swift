import SwiftUI

@main
struct LiquidNFSApp: App {
    @ViewState private var model = AppModel.shared
    @ViewState private var tilt = Tilt()
    @Environment(\.scenePhase) private var phase
    @ViewState private var slept = false

    var body: some Scene {
        #if os(macOS)
        Window("LiquidNFS", id: "main") {
            RootView().environment(model).environment(tilt).frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 1180, height: 780)
        .commands { CommandGroup(replacing: .newItem) { NewShareButton() } }

        MenuBarExtra("LiquidNFS", systemImage: "externaldrive.connected.to.line.below.fill") {
            MenuBarPanel().environment(model)
        }
        .menuBarExtraStyle(.window)
        #else
        WindowGroup {
            RootView().environment(model).environment(tilt)
        }
        .onChange(of: phase, initial: true) {
            if phase == .active {
                tilt.start()
                // Connections die in the background, but not when Control Center merely covers the app.
                if slept { Task { await model.reconnect() } }
                slept = false
            } else {
                tilt.stop()
                if phase == .background { slept = true }
            }
        }
        #endif
    }
}
