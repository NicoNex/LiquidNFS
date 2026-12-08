import SwiftUI

@main
struct LiquidNFSApp: App {
    @State private var model = AppModel()
    @State private var tilt = Tilt()
    @Environment(\.scenePhase) private var phase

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
                Task { await model.reconnect() }
            } else {
                tilt.stop()
            }
        }
        #endif
    }
}
