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
              let image = unsafeBitCast(symbol, to: Capture.self)(.null, CGWindowListOption.optionIncludingWindow.rawValue, UInt32(window.windowNumber), 0)?.takeRetainedValue()
        else { print("no capture"); exit(1) }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: file))
        exit(0)
    }
}
#endif
