import CNFS
import Foundation
import UniformTypeIdentifiers

public struct NFSEntry: Hashable, Identifiable, Sendable {
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
    public let modified: Date
    public var id: String { name }
    public var type: UTType? { UTType(filenameExtension: (name as NSString).pathExtension) }
    public init(name: String, isDirectory: Bool, size: Int64, modified: Date) {
        (self.name, self.isDirectory, self.size, self.modified) = (name, isDirectory, size, modified)
    }
}

public struct NFSError: LocalizedError, Sendable {
    public let code: Int32
    public let message: String
    /// The share itself couldn't be reached, so this says nothing about any file in it.
    public fileprivate(set) var whileConnecting = false
    public init(code: Int32, message: String) { (self.code, self.message) = (code, message) }

    public enum Kind: Sendable { case unreachable, denied, notFound, exists, readOnly, other }
    public var kind: Kind {
        switch code {
        case ENOENT: return .notFound
        case EACCES, EPERM: return .denied
        case EEXIST: return .exists
        case EROFS: return .readOnly
        case ENOTEMPTY, ENOSPC, EDQUOT, ENOTDIR, EISDIR: return .other
        case ETIMEDOUT, ECONNREFUSED, ECONNRESET, EHOSTUNREACH, ENETUNREACH, ENOTCONN, EPIPE: return .unreachable
        default: break
        }
        // Only now the text, and only whole phrases: it may quote the name of a file.
        let text = message.lowercased()
        func has(_ phrases: String...) -> Bool { phrases.contains(where: text.contains) }
        if has("timed out", "host is unreachable", "network is unreachable", "connection refused", "failed to connect", "no route to host", "can not resolve", "can't resolve", "invalid address", "connection closed", "reconnect failed",
               "timeout reached", "socket closed", "socket error", "read from socket", "remote side closed connection", "failed to reconnect", "cannot resolve", "but not connected", "pollhup") { return .unreachable }
        if has("3err_acces", "4err_access", "err_perm", "err_wrongsec", "permission denied", "operation not permitted", "not accepted", "access denied") { return .denied }
        if has("err_noent", "no such file or directory") { return .notFound }
        return .other
    }

    public var errorDescription: String? {
        switch kind {
        case .unreachable: String(localized: "Server unreachable")
        case .denied: String(localized: "Access denied by the server")
        case .notFound: String(localized: "Not found on the server")
        case .exists: String(localized: "An item with this name already exists")
        case .readOnly: String(localized: "This share is read only")
        case .other: message
        }
    }

    public var recoverySuggestion: String? {
        switch kind {
        case .unreachable: String(localized: "Check the address, and that you're on the same network or VPN.")
        case .denied: String(localized: "On the server, add “insecure” (non-privileged ports) to the export and allow this device's address.")
        case .notFound: String(localized: "Check the shared path.")
        default: nil
        }
    }
}

/// One connection to one export. libnfs runs its own service thread, so calls may overlap and it
/// pipelines them on the socket. Calls block, so they run on `queue`, never on Swift's thread pool;
/// each holds on to the client, which disconnects after the last.
public final class NFSClient: @unchecked Sendable {
    private let nfs: OpaquePointer
    private let queue = DispatchQueue(label: "nfs", qos: .userInitiated, attributes: .concurrent)
    /// 3, or 4 for any NFSv4 dialect, then the path the server really serves.
    public let majorVersion: Int
    public let servedPath: String
    public let readOnly: Bool

    private init(_ nfs: OpaquePointer, version: Int32, path: String, readOnly: Bool) {
        (self.nfs, majorVersion, servedPath, self.readOnly) = (nfs, version == 3 ? 3 : 4, path, readOnly)
    }

    /// Disconnects when nobody uses it any more. Saying goodbye to the server blocks, so it's done elsewhere.
    deinit {
        nonisolated(unsafe) let nfs = nfs
        DispatchQueue.global(qos: .utility).async { Self.destroy(nfs) }
    }

    private static func destroy(_ nfs: OpaquePointer) {
        nfs_mt_service_thread_stop(nfs)
        nfs_umount(nfs)
        nfs_destroy_context(nfs)
    }

    // MARK: Connecting

    public static func connect(to share: Share, timeout: Int32 = defaultTimeout) async throws -> NFSClient {
        do { return try await onThread { try connectNow(share, timeout) } } catch var error as NFSError {
            error.whileConnecting = true
            throw error
        }
    }

    /// Paths the server's MOUNT service lists; NFSv4-only servers list none.
    public static func exports(host: String, port: Int) async -> [String] {
        (try? await onThread {
            final class Box { var paths: [String] = [] }
            let box = Box()
            _ = cnfs_exports(host, Int32(port), 5000, { info, path in
                Unmanaged<Box>.fromOpaque(info!).takeUnretainedValue().paths.append(String(cString: path!))
            }, Unmanaged.passUnretained(box).toOpaque())
            return box.paths.sorted()
        }) ?? []
    }

    private static func onThread<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result(catching: work)) }
        }
    }

    private static func connectNow(_ share: Share, _ timeout: Int32) throws -> NFSClient {
        func attempt(_ dialect: Int32, _ path: String) throws -> NFSClient {
            do { return try open(share, dialect, path, traverse: true, timeout) } catch let e as NFSError where e.message.contains("Procedure not available") {
                // Userspace servers without MOUNT EXPORT can't do nested exports: mount them flat.
                return try open(share, dialect, path, traverse: false, timeout)
            }
        }
        func v4() throws -> NFSClient {
            var first: Error?
            for path in v4Candidates(share.export) {
                do {
                    do { return try attempt(NFS_V4_2, path) } catch let e as NFSError where e.message.contains("MINOR_VERS_MISMATCH") {
                        return try attempt(4, path)
                    }
                } catch let e as NFSError where e.kind == .notFound { first = first ?? e }
            }
            throw first ?? NFSError(code: ENOENT, message: "No such file")
        }
        switch share.version {
        case .v3: return try attempt(3, share.export)
        case .v4: return try v4()
        case .auto:
            // v4 first: one port, so it gets through firewalls. A server that times out would only do it again on v3.
            do { return try v4() } catch let e as NFSError where !e.message.lowercased().contains("timed out") {
                // A server without v3 can't be reached there: when it refused on v4, that is the real reason.
                do { return try attempt(3, share.export) } catch let v3 as NFSError where v3.kind == .unreachable && [.denied, .notFound].contains(e.kind) { throw e }
            }
        }
    }

    private static func open(_ share: Share, _ dialect: Int32, _ path: String, traverse: Bool, _ timeout: Int32) throws -> NFSClient {
        guard let nfs = nfs_init_context() else { throw NFSError(code: ENOMEM, message: "Out of memory") }
        // NFSv4 tells clients apart by name. libnfs makes one from a clock that on Apple systems only counts seconds, so
        // attempts in quick succession look like one client starting over, and the server refuses the later ones.
        nfs4_set_client_name(nfs, "LiquidNFS \(UUID().uuidString)")
        withUnsafeBytes(of: UInt64.random(in: .min ... .max)) { nfs4_set_verifier(nfs, $0.baseAddress!.assumingMemoryBound(to: CChar.self)) }
        nfs_set_timeout(nfs, timeout)
        nfs_set_autoreconnect(nfs, defaultAutoreconnect) // bounded: a vanished server must fail calls, not hang them
        if share.port > 0 {
            nfs_set_nfsport(nfs, Int32(share.port))
            if share.mountPort > 0 { nfs_set_mountport(nfs, Int32(share.mountPort)) }
        }
        nfs_set_auto_traverse_mounts(nfs, traverse ? 1 : 0)
        if let uid = share.uid { nfs_set_uid(nfs, Int32(clamping: uid)) }
        if let gid = share.gid { nfs_set_gid(nfs, Int32(clamping: gid)) }
        if share.readOnly { nfs_set_readonly(nfs, 1) }
        var rc = nfs_set_version(nfs, dialect)
        if rc == 0 { rc = applyTuning(share.libnfs, nfs) } // last, so each one overrides the settings above
        if rc == 0 { rc = nfs_mount(nfs, share.host, path) }
        if rc == 0, nfs_mt_service_thread_start(nfs) != 0 { nfs_umount(nfs); rc = -EAGAIN }
        guard rc == 0 else {
            defer { nfs_destroy_context(nfs) }
            throw error(nfs, rc)
        }
        return NFSClient(nfs, version: dialect, path: path, readOnly: share.readOnly)
    }

    /// Milliseconds; the editor shows them as libnfs' timeo, in tenths of a second.
    public static let defaultTimeout: Int32 = 10_000
    static let defaultAutoreconnect: Int32 = 3

    /// Re-formatted from the parsed values, so only known keys with whole numbers reach libnfs.
    static func applyTuning(_ options: String?, _ nfs: OpaquePointer) -> Int32 {
        guard let options = LibnfsOption.format(LibnfsOption.parse(options)) else { return 0 }
        // No host: libnfs then reads everything after "?" as arguments, and parsing applies each one to nfs.
        guard let url = nfs_parse_url_incomplete(nfs, "nfs://?\(options)") else { return -EINVAL }
        nfs_destroy_url(url)
        return 0
    }

    /// NFSv4 paths start at the server's pseudo-root, so "/srv/nfs4/media" may be served as "/media".
    static func v4Candidates(_ export: String) -> [String] {
        let parts = export.split(separator: "/")
        return parts.isEmpty ? ["/"] : parts.indices.map { "/" + parts[$0...].joined(separator: "/") }
    }

    private static func error(_ nfs: OpaquePointer, _ rc: Int32) -> NFSError {
        let text = nfs_get_error(nfs).map { String(cString: $0) } ?? ""
        return NFSError(code: -rc, message: text.isEmpty ? String(cString: strerror(-rc)) : text)
    }

    // MARK: Calls

    @discardableResult
    private func call<T: Sendable>(_ work: @escaping @Sendable (OpaquePointer) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            queue.async { [self] in
                done.resume(with: Result { try work(nfs) })
            }
        }
    }

    @discardableResult
    private static func check(_ nfs: OpaquePointer, _ rc: Int32) throws -> Int {
        if rc < 0 { throw error(nfs, rc) }
        return Int(rc)
    }

    public func list(_ path: String) async throws -> [NFSEntry] {
        try await call { nfs in
            var dir: OpaquePointer?
            try Self.check(nfs, nfs_opendir(nfs, path, &dir))
            defer { nfs_closedir(nfs, dir) }
            var entries: [NFSEntry] = []
            while let e = nfs_readdir(nfs, dir)?.pointee {
                let name = String(cString: e.name)
                guard name != ".", name != ".." else { continue }
                let kind = mode_t(truncatingIfNeeded: e.mode) & S_IFMT
                // A link is shown as what it points to, as `stat` does.
                if kind == S_IFLNK, let target = try? Self.stat(nfs, (path as NSString).appendingPathComponent(name)) {
                    entries.append(target)
                    continue
                }
                entries.append(NFSEntry(
                    name: name, isDirectory: kind == S_IFDIR, size: Int64(clamping: e.size),
                    modified: Date(timeIntervalSince1970: Double(e.mtime.tv_sec) + Double(e.mtime_nsec) / 1e9)))
            }
            return entries
        }
    }

    public func stat(_ path: String) async throws -> NFSEntry {
        try await call { try Self.stat($0, path) }
    }

    private static func stat(_ nfs: OpaquePointer, _ path: String) throws -> NFSEntry {
        var st = nfs_stat_64()
        try check(nfs, nfs_stat64(nfs, path, &st))
        return NFSEntry(
            name: (path as NSString).lastPathComponent, isDirectory: mode_t(truncatingIfNeeded: st.nfs_mode) & S_IFMT == S_IFDIR,
            size: Int64(clamping: st.nfs_size),
            modified: Date(timeIntervalSince1970: Double(st.nfs_mtime) + Double(st.nfs_mtime_nsec) / 1e9))
    }

    /// Follows links to the file that writing to `path` would change.
    func resolve(_ path: String) async throws -> String {
        try await call { [servedPath] nfs in
            let outside = NFSError(code: EXDEV, message: String(localized: "This link points outside the share."))
            var path = path
            for _ in 0..<16 {
                var st = nfs_stat_64()
                let rc = nfs_lstat64(nfs, path, &st)
                if rc == -ENOENT { return path }
                try Self.check(nfs, rc)
                guard mode_t(truncatingIfNeeded: st.nfs_mode) & S_IFMT == S_IFLNK else { return path }
                var buffer = [CChar](repeating: 0, count: 4097)
                try Self.check(nfs, nfs_readlink(nfs, path, &buffer, 4096))
                let target = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                var parts = path.split(separator: "/").dropLast()
                if target.hasPrefix("/") {
                    // Absolute means on the server's own disk, where the share is only a part.
                    let base = servedPath.hasSuffix("/") ? servedPath : servedPath + "/"
                    guard target.hasPrefix(base) else { throw outside }
                    parts = []
                    path = String(target.dropFirst(base.count))
                } else { path = target }
                for part in path.split(separator: "/") where part != "." {
                    if part != ".." { parts.append(part) } else if parts.popLast() == nil { throw outside }
                }
                path = "/" + parts.joined(separator: "/")
            }
            throw NFSError(code: ELOOP, message: "Too many links")
        }
    }

    /// Gives `target` the permissions of `source`, and its owner if the server lets us. Does nothing when there is no `source`.
    func copyPermissions(from source: String, to target: String) async throws {
        try await call { nfs in
            var st = nfs_stat_64()
            let rc = nfs_stat64(nfs, source, &st)
            if rc == -ENOENT { return }
            try Self.check(nfs, rc)
            // Before the owner: whoever gives a file away can't change it any more.
            let changed = nfs_chmod(nfs, target, Int32(st.nfs_mode & 0o7777))
            if changed < 0 {
                // Some disks have no permissions to set. That's fine, unless it would let more people in than before.
                let failure = Self.error(nfs, changed)
                var new = nfs_stat_64()
                try Self.check(nfs, nfs_stat64(nfs, target, &new))
                if new.nfs_mode & 0o777 & ~st.nfs_mode != 0 { throw failure }
            }
            _ = nfs_chown(nfs, target, Int32(truncatingIfNeeded: st.nfs_uid), Int32(truncatingIfNeeded: st.nfs_gid))
        }
    }

    public func capacity() async throws -> Capacity {
        try await call { nfs in
            var fs = nfs_statvfs_64()
            try Self.check(nfs, nfs_statvfs64(nfs, "/", &fs))
            func bytes(_ blocks: UInt64) -> Int64 {
                let (n, overflow) = blocks.multipliedReportingOverflow(by: fs.f_frsize)
                return overflow ? .max : Int64(clamping: n)
            }
            return Capacity(total: bytes(fs.f_blocks), free: bytes(fs.f_bavail))
        }
    }

    public func makeDirectory(_ path: String) async throws { try await call { try Self.check($0, nfs_mkdir($0, path)) } }
    public func rename(_ from: String, to: String) async throws { try await call { try Self.check($0, nfs_rename($0, from, to)) } }

    /// A link is deleted itself, never what it points to: listings show links as their targets, so this asks the server.
    public func delete(_ path: String, recursive: Bool = false) async throws {
        let isDirectory = try await call { nfs in
            var st = nfs_stat_64()
            try Self.check(nfs, nfs_lstat64(nfs, path, &st))
            return mode_t(truncatingIfNeeded: st.nfs_mode) & S_IFMT == S_IFDIR
        }
        if isDirectory, recursive {
            for entry in try await list(path) {
                try Task.checkCancellation()
                try await delete((path as NSString).appendingPathComponent(entry.name), recursive: true)
            }
        }
        try await call { try Self.check($0, isDirectory ? nfs_rmdir($0, path) : nfs_unlink($0, path)) }
    }

    // MARK: Files

    /// An open file. Close it with `close(_:)`.
    public struct File: @unchecked Sendable { fileprivate let handle: OpaquePointer }

    public func open(_ path: String, flags: Int32 = O_RDONLY) async throws -> File {
        try await call { nfs in
            var fh: OpaquePointer?
            try Self.check(nfs, nfs_open2(nfs, path, flags, 0o644, &fh))
            return File(handle: fh!)
        }
    }

    public func close(_ file: File) async throws { try await call { try Self.check($0, nfs_close($0, file.handle)) } }

    /// Fewer bytes than asked only at the end of the file.
    public func read(_ file: File, at offset: Int64, count: Int) async throws -> Data {
        try await call { nfs in
            var data = Data(count: count)
            var got = 0
            while got < count {
                let n = try data.withUnsafeMutableBytes {
                    try Self.check(nfs, nfs_pread(nfs, file.handle, $0.baseAddress! + got, count - got, UInt64(offset) + UInt64(got)))
                }
                if n == 0 { break }
                got += n
            }
            return got == count ? data : data.prefix(got)
        }
    }

    public func write(_ file: File, at offset: Int64, _ data: Data) async throws {
        try await call { nfs in
            var sent = 0
            while sent < data.count {
                let n = try data.withUnsafeBytes {
                    try Self.check(nfs, nfs_pwrite(nfs, file.handle, $0.baseAddress! + sent, data.count - sent, UInt64(offset) + UInt64(sent)))
                }
                guard n > 0 else { throw NFSError(code: EIO, message: "Short write") }
                sent += n
            }
        }
    }

    public func sync(_ file: File) async throws { try await call { try Self.check($0, nfs_fsync($0, file.handle)) } }
}
