import Foundation
import NFSKit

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
