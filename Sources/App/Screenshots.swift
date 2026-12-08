#if SCREENSHOTS && os(macOS)
import AppKit

/// `make screenshots`: the app photographs its own window, glass included, and quits. An app may always capture
/// its own windows, so this needs no Screen Recording permission. Never compiled into releases.
enum Screenshots {
    /// Selects the share whose id it carries.
    static let show = Notification.Name("show")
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
        func capture() -> CGImage {
            let image = unsafeBitCast(symbol, to: Capture.self)(.null, CGWindowListOption.optionIncludingWindow.rawValue, UInt32(window.windowNumber), 0)?.takeRetainedValue()
            guard let image else { print("no capture"); exit(1) }
            return image
        }
        func save(_ image: CGImage, _ file: String) {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: file))
        }
        // A file name with %03d records a short film: a share goes off and on, then the others have their turn.
        if file.contains("%") {
            let model = AppModel.shared, shares = model.shares
            func select(_ share: Int) { NotificationCenter.default.post(name: show, object: shares[share].id) }
            var film: [CGImage] = []
            let start = ContinuousClock.now
            for frame in 0..<200 {
                switch frame {
                case 24: model.setMounted(false, shares[0])
                case 54: model.setMounted(true, shares[0])
                case 100: select(1)
                case 136: select(2)
                case 172: select(0)
                default: break
                }
                // Made smaller at once and saved at the end, or it couldn't keep up.
                let image = capture(), width = 1200, height = image.height * width / image.width
                if let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    context.interpolationQuality = .high
                    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                    film.append(context.makeImage()!)
                }
                try? await Task.sleep(until: start + .milliseconds(50) * (frame + 1))
            }
            print("film took", ContinuousClock.now - start, "instead of 10 seconds")
            for (frame, image) in film.enumerated() { save(image, String(format: file, frame)) }
        } else { save(capture(), file) }
        exit(0)
    }
}
#endif
