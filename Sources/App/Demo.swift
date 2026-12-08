import Foundation
import NFSKit
import SwiftUI
import UniformTypeIdentifiers

/// Made-up shares for screenshots and trying the app without a server: set LIQUIDNFS_DEMO=1.
enum Demo {
    static let isOn = ProcessInfo.processInfo.environment["LIQUIDNFS_DEMO"] != nil
    /// Screen to open straight away: "detail", "editor".
    static let screen = ProcessInfo.processInfo.environment["LIQUIDNFS_DEMO"] ?? ""

    static let shares: [Share] = [
        make(0, "Movies", "nas.local", "/volume1/movies", used: 5.8, total: 8),
        make(1, "Photos", "nas.local", "/volume1/photos", used: 1.9, total: 4),
        make(2, "Music", "studio.local", "/srv/music", used: 0.6, total: 2),
        make(3, "Backups", "vault.local", "/tank/backups", used: 9.1, total: 12, on: false),
    ]

    static func version(_ share: Share) -> String { share.host == "studio.local" ? "NFSv3" : "NFSv4.1" }

    static func list(_ share: Share, _ path: String) -> [NFSEntry] {
        func folder(_ name: String, _ days: Double) -> NFSEntry { entry(name, true, 0, days) }
        func file(_ name: String, _ gb: Double, _ days: Double) -> NFSEntry { entry(name, false, gb, days) }
        if path != "/" { return [file("Part One.mp4", 2.4, 3), file("Part Two.mp4", 2.6, 3), file("Notes.pdf", 0.002, 2)] }
        return switch share.name {
        case "Movies": [folder("Documentaries", 2), folder("Short Films", 9), folder("Soundtracks", 14),
                        file("Northern Islands.mp4", 9.7, 1), file("River at Night.mp4", 18.2, 4), file("The Lighthouse Keeper.mov", 22.6, 21), file("Trailer Reel.mp4", 0.48, 30)]
        case "Photos": [folder("2025", 200), folder("2026", 1), file("Dolomites.heic", 0.004, 5), file("Harbour.jpg", 0.006, 8)]
        case "Music": [folder("Ambient", 12), folder("Jazz", 40), file("Field Recording.flac", 0.21, 3)]
        default: [folder("Laptop", 1), folder("Server", 1)]
        }
    }

    /// A little sunset, different for each name.
    @MainActor static func thumbnail(_ entry: NFSEntry, _ type: UTType) -> CGImage? {
        guard type.conforms(to: .image) || type.conforms(to: .movie) else { return nil }
        let seed = Double(entry.name.unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 997 }) / 997
        func color(_ shift: Double, _ brightness: Double) -> Color { Color(hue: (seed + shift).truncatingRemainder(dividingBy: 1), saturation: 0.65, brightness: brightness) }
        return ImageRenderer(content: ZStack {
            LinearGradient(colors: [color(0, 0.45), color(0.12, 0.95)], startPoint: .top, endPoint: .bottom)
            Circle().fill(.white.opacity(0.85)).frame(width: 44).offset(x: seed * 60 - 30, y: -14)
            Ellipse().fill(color(0.55, 0.4)).frame(width: 220, height: 90).offset(x: -40, y: 70)
            Ellipse().fill(color(0.6, 0.25)).frame(width: 200, height: 80).offset(x: 60, y: 78)
        }.frame(width: 160, height: 160)).cgImage
    }

    private static func entry(_ name: String, _ dir: Bool, _ gb: Double, _ days: Double) -> NFSEntry {
        NFSEntry(name: name, isDirectory: dir, size: Int64(gb * 1e9), modified: Date(timeIntervalSinceNow: -days * 86400))
    }

    private static func make(_ n: UInt8, _ name: String, _ host: String, _ export: String, used: Double, total: Double, on: Bool = true) -> Share {
        var share = Share()
        share.id = UUID(uuid: (n, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n))
        (share.name, share.host, share.export, share.mounted) = (name, host, export, on)
        share.capacity = Capacity(total: Int64(total * 1e12), free: Int64((total - used) * 1e12))
        return share
    }
}
