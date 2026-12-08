import Foundation

public enum NFSVersion: String, Codable, CaseIterable, Sendable { case auto, v3, v4 }

public struct Capacity: Codable, Hashable, Sendable {
    public var total: Int64
    public var free: Int64
    public var used: Int64 { max(0, total - free) }
    public var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
    public init(total: Int64, free: Int64) { self.total = total; self.free = free }
}

/// A network folder the user added. `mounted` is what the user wants, and survives relaunches.
public struct Share: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var name = ""
    public var host = ""
    public var export = ""
    public var version = NFSVersion.auto
    /// 0 asks the server's portmapper.
    public var port = 0
    /// AUTH_SYS identity; nil keeps the system's. Ignored by macOS mounts, which use your own account.
    public var uid: Int?
    public var gid: Int?
    public var readOnly = false
    public var mounted = false
    /// Optional so that lists saved before it existed still load.
    private var thumbnails: Bool?
    public var showsThumbnails: Bool {
        get { thumbnails ?? true }
        set { thumbnails = newValue }
    }
    /// Last known, so the interface has a level to show before the server answers.
    public var capacity: Capacity?

    public init() {}

    /// Small servers answer MOUNT on their NFS port; standard ones, on 2049, keep it elsewhere and the portmapper (0) knows where.
    public var mountPort: Int { port == 2049 ? 0 : port }
    public var address: String { "\(host):\(export)" }
    /// Same server settings: a live connection can be kept.
    public func connectsLike(_ other: Share) -> Bool {
        var copy = other
        (copy.name, copy.mounted, copy.capacity, copy.thumbnails) = (name, mounted, capacity, thumbnails)
        return copy == self
    }
}

/// The share list on disk. On iOS it sits in the app group, where the Files extension and widget read it.
public enum ShareStore {
    public static let folder: URL = {
        #if os(iOS)
        // Sideloading tools rename the group and leave the new name in ALTAppGroups.
        let info = Bundle.main.infoDictionary ?? [:]
        for group in (info["ALTAppGroups"] as? [String] ?? []) + [info["AppGroup"] as? String ?? ""] {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) { return url }
        }
        #endif
        let url = URL.applicationSupportDirectory.appending(path: "LiquidNFS")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private static var file: URL { folder.appending(path: "shares.json") }

    public static func load() -> [Share] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        do { return try JSONDecoder().decode([Share].self, from: data) } catch {
            // Keep the unreadable list instead of overwriting it on the next save.
            try? FileManager.default.moveItem(at: file, to: folder.appending(path: "shares-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
            return []
        }
    }

    public static func save(_ shares: [Share]) throws {
        try JSONEncoder().encode(shares).write(to: file, options: .atomic)
    }
}
