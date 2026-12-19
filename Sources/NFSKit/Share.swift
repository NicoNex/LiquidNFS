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
    /// libnfs URL arguments, like "timeo=150&dircache=0"; nil keeps the defaults. Used by LiquidNFS's own connection, not by a macOS mount.
    public var libnfs: String?
    /// Last known, so the interface has a level to show before the server answers.
    public var capacity: Capacity?

    public init() {}

    /// Small servers answer MOUNT on their NFS port; standard ones, on 2049, keep it elsewhere and the portmapper (0) knows where.
    public var mountPort: Int { port == 2049 ? 0 : port }
    public var address: String { "\(host):\(export)" }
    /// The name the editor gives when none is typed: the folder's last component, or the server for "/".
    public var defaultName: String {
        let last = (export as NSString).lastPathComponent
        return last.isEmpty || last == "/" ? host : last
    }
    /// Same server settings: a live connection can be kept.
    public func connectsLike(_ other: Share) -> Bool {
        var copy = other
        (copy.name, copy.mounted, copy.capacity, copy.thumbnails) = (name, mounted, capacity, thumbnails)
        return copy == self
    }
    /// Same system mount and Files location: libnfs tuning only reaches LiquidNFS's own connections.
    public func mountsLike(_ other: Share) -> Bool {
        var copy = other
        copy.libnfs = libnfs
        return connectsLike(copy)
    }
}

/// The libnfs URL arguments the editor offers, with the value used when one is left empty.
public enum LibnfsOption: String, CaseIterable, Sendable {
    // No tcp-syncnt: Darwin has no TCP_SYNCNT, so libnfs sets an option that does nothing there.
    case timeo, retrans, autoreconnect, dircache, rsize, wsize, readdirBuffer = "readdir-buffer"

    /// libnfs' own, except timeo and autoreconnect, which LiquidNFS sets.
    public var defaultValue: String {
        switch self {
        case .timeo: "\(NFSClient.defaultTimeout / 100)"
        case .retrans: "2"
        case .autoreconnect: "\(NFSClient.defaultAutoreconnect)"
        case .dircache: "1"
        case .rsize, .wsize: "1048576"
        case .readdirBuffer: "8192"
        }
    }

    private var range: ClosedRange<Int> {
        switch self {
        case .timeo: 100 ... Int(Int32.max) / 100 // libnfs multiplies it by 100 in an int
        // autoreconnect stops at 0: libnfs' -1, forever, would hang calls to a server that is gone.
        case .retrans, .dircache, .autoreconnect: 0 ... Int(Int32.max)
        case .rsize, .wsize, .readdirBuffer: 1 ... Int(Int32.max)
        }
    }

    /// libnfs reads values with atoi, which turns anything but a whole number in range into something else.
    public func isValid(_ value: String) -> Bool { value.isEmpty || Int(value).map(range.contains) == true }

    /// "dircache=0&timeo=150" -> [.dircache: "0", .timeo: "150"]; unknown keys and empty or invalid values are dropped.
    public static func parse(_ options: String?) -> [LibnfsOption: String] {
        var values: [LibnfsOption: String] = [:]
        for pair in (options ?? "").split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2, let option = LibnfsOption(rawValue: parts[0]), !parts[1].isEmpty, option.isValid(parts[1]) { values[option] = parts[1] }
        }
        return values
    }

    /// The inverse of `parse`, in a fixed order so an unchanged share saves the same string; nil when empty.
    public static func format(_ values: [LibnfsOption: String]) -> String? {
        let text = allCases.compactMap { option in values[option].flatMap { $0.isEmpty ? nil : "\(option.rawValue)=\($0)" } }.joined(separator: "&")
        return text.isEmpty ? nil : text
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
