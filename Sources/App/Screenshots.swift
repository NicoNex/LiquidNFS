#if SCREENSHOTS && os(macOS)
import AppKit

/// `make screenshots`: the app photographs its own window, glass included, and quits. An app may always capture
/// its own windows, so this needs no Screen Recording permission. Never compiled into releases.
enum Screenshots {
    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    @MainActor static func run() async {
        let environment = ProcessInfo.processInfo.environment
        guard let file = environment["LIQUIDNFS_SHOT"] else { return }
        NSApp.appearance = NSAppearance(named: environment["LIQUIDNFS_LIGHT"] == nil ? .darkAqua : .aqua)
        NSApp.activate()
        try? await Task.sleep(for: .seconds(4))
        // Deprecated and hidden from Swift, but the only capture that includes glass without asking.
        guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage"),
              let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain && $0.sheetParent == nil }).map({ $0.attachedSheet ?? $0 }),
              window.windowNumber > 0
        else { print("no capture"); exit(1) }
        func save(_ file: String) {
            let image = unsafeBitCast(symbol, to: Capture.self)(.null, CGWindowListOption.optionIncludingWindow.rawValue, UInt32(window.windowNumber), 0)?.takeRetainedValue()
            guard let image else { print("no capture"); exit(1) }
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: file))
        }
        // A file name with %03d records a short film, switching the share off and on.
        if file.contains("%") {
            let model = AppModel.shared
            let start = ContinuousClock.now
            for frame in 0..<100 {
                if frame == 25 { model.setMounted(false, model.shares[0]) }
                if frame == 50 { model.setMounted(true, model.shares[0]) }
                save(String(format: file, frame))
                try? await Task.sleep(until: start + .milliseconds(60) * (frame + 1))
            }
        } else { save(file) }
        exit(0)
    }
}
#endif
