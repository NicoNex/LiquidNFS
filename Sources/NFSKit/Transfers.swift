import Foundation

private let chunk = 512 * 1024
private let window = 8

extension NFSClient {
    /// Runs `body` with an open file, closing it whatever happens.
    func with<T>(_ path: String, flags: Int32, _ body: (File) async throws -> T) async throws -> T {
        let file = try await open(path, flags: flags)
        do {
            let result = try await body(file)
            try await close(file)
            return result
        } catch {
            try? await close(file)
            throw error
        }
    }

    /// Sliding window of parallel transfers: the link's bandwidth, not its latency, sets the speed.
    private func slide(_ size: Int64, _ progress: Progress?, _ step: @escaping @Sendable (Int64) async throws -> Int) async throws {
        progress?.totalUnitCount = max(size, 1)
        if size == 0 { progress?.completedUnitCount = 1 }
        try await withThrowingTaskGroup(of: Int.self) { group in
            var next: Int64 = 0
            func add() {
                guard next < size else { return }
                let at = next
                next += Int64(chunk)
                group.addTask { try await step(at) }
            }
            for _ in 0..<window { add() }
            while let n = try await group.next() {
                if progress?.isCancelled == true { throw CancellationError() }
                progress?.completedUnitCount += Int64(n)
                add()
            }
        }
    }

    /// `size` saves asking the server, when a listing already told.
    public func download(_ path: String, to url: URL, size: Int64? = nil, progress: Progress? = nil) async throws {
        let size = if let size { size } else { try await stat(path).size }
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let local = try FileHandle(forWritingTo: url)
        defer { try? local.close() }
        let fd = local.fileDescriptor
        try await with(path, flags: O_RDONLY) { file in
            try await slide(size, progress) { at in
                let want = Int(min(Int64(chunk), size - at))
                let data = try await self.read(file, at: at, count: want)
                guard data.count == want else { throw NFSError(code: EIO, message: "The file changed while it was being read") }
                let n = data.withUnsafeBytes { pwrite(fd, $0.baseAddress, want, at) }
                guard n == want else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                return want
            }
        }
    }

    /// Uploads beside the destination, then renames over it: readers never see half a file, and a lost
    /// connection leaves the old one intact.
    public func upload(_ url: URL, to path: String, progress: Progress? = nil) async throws {
        let local = try FileHandle(forReadingFrom: url)
        defer { try? local.close() }
        let fd = local.fileDescriptor
        let size = Int64(try local.seekToEnd())
        let path = try await resolve(path)
        let folder = (path as NSString).deletingLastPathComponent
        let temporary = (folder as NSString).appendingPathComponent(".liquidnfs-\(UUID().uuidString)")
        do {
            try await with(temporary, flags: O_WRONLY | O_CREAT | O_EXCL) { file in
                try await slide(size, progress) { at in
                    var data = Data(count: Int(min(Int64(chunk), size - at)))
                    let count = data.count
                    let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, at) }
                    guard n == count else { throw POSIXError(.EIO) }
                    try await self.write(file, at: at, data)
                    return count
                }
                try await sync(file)
            }
            try await copyPermissions(from: path, to: temporary)
            try await rename(temporary, to: path)
        } catch {
            // A cancelled task still has to clean up, so this runs outside it.
            await Task.detached { try? await self.delete(temporary) }.value
            throw error
        }
    }

    /// Copies a file or a whole folder from the share into `folder` on this device, under a name not taken there.
    @discardableResult
    public func copy(_ path: String, into folder: URL, progress: Progress? = nil) async throws -> URL {
        let entry = try await stat(path)
        let url = folder.appending(path: await freeName(entry.name) { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) })
        do { try await copyOut(entry, path, url, progress, depth: 0) } catch {
            try? FileManager.default.removeItem(at: url) // only what this call created: the name was free
            throw error
        }
        return url
    }

    private func copyOut(_ entry: NFSEntry, _ path: String, _ url: URL, _ progress: Progress?, depth: Int) async throws {
        guard entry.isDirectory else { return try await download(path, to: url, size: entry.size, progress: progress) }
        // Listings follow links, so a link to a parent folder would go round forever.
        guard depth < 64 else { throw NFSError(code: ELOOP, message: String(localized: "Too many nested folders")) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        try await eachChild(try await list(path), progress) { child, part in
            // This disk may ignore case where the server doesn't: "a.jpg" and "A.jpg" must not land on one file.
            let target = url.appending(path: await freeName(child.name) { FileManager.default.fileExists(atPath: url.appending(path: $0).path) })
            try await copyOut(child, (path as NSString).appendingPathComponent(child.name), target, part, depth: depth + 1)
        }
    }

    /// Copies a file or a whole folder from this device into the folder at `path` on the share, under a name not taken there.
    public func copy(_ url: URL, into path: String, progress: Progress? = nil) async throws {
        let name = try await freeName(url.lastPathComponent) { try await exists((path as NSString).appendingPathComponent($0)) }
        try await copyIn(url, (path as NSString).appendingPathComponent(name), progress)
    }

    private func copyIn(_ url: URL, _ path: String, _ progress: Progress?) async throws {
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return try await upload(url, to: path, progress: progress) }
        try await makeDirectory(path)
        do {
            try await eachChild(try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey]), progress) { child, part in
                try await copyIn(child, (path as NSString).appendingPathComponent(child.lastPathComponent), part)
            }
        } catch {
            // A file upload cleans up after itself; half a folder this made goes here, outside the cancelled task.
            await Task.detached { try? await self.delete(path, recursive: true) }.value
            throw error
        }
    }

    /// Runs `body` on each item of a folder, giving each an equal share of `progress`.
    private func eachChild<T>(_ items: [T], _ progress: Progress?, _ body: (T, Progress?) async throws -> Void) async throws {
        progress?.totalUnitCount = Int64(max(items.count, 1))
        for item in items {
            if progress?.isCancelled == true { throw CancellationError() }
            try Task.checkCancellation()
            try await body(item, progress.map { Progress(totalUnitCount: 1, parent: $0, pendingUnitCount: 1) })
        }
        if items.isEmpty { progress?.completedUnitCount = 1 }
    }

    /// Renames, but never over another item. Names differing only in case may be the very same file on a case-insensitive server:
    /// there the listing tells, as it holds the new name only when that's another file.
    public func move(_ from: String, to: String) async throws {
        guard from != to else { return }
        func listed(_ path: String) async throws -> Bool {
            let name = (path as NSString).lastPathComponent
            return try await list((path as NSString).deletingLastPathComponent).contains { $0.name == name }
        }
        if try await from.lowercased() == to.lowercased() ? listed(to) : exists(to) {
            // With the old name gone this is a second try, and the first worked though its answer got lost.
            guard try await listed(from) else { return }
            throw NFSError(code: EEXIST, message: "")
        }
        try await rename(from, to: to)
    }

    public func exists(_ path: String) async throws -> Bool {
        do { _ = try await stat(path); return true } catch let error as NFSError where error.kind == .notFound { return false }
    }
}

/// "Photo.jpg", then "Photo 2.jpg", "Photo 3.jpg"…: the first that `taken` says is free, as Finder does.
func freeName(_ name: String, taken: (String) async throws -> Bool) async rethrows -> String {
    let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
    var candidate = name, n = 2
    while try await taken(candidate) {
        candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
        n += 1
    }
    return candidate
}

/// Random access for media players. Reads come from whole blocks, and once they turn sequential the
/// next blocks are fetched in parallel with a window that doubles, like kernel read-ahead. A seek resets it.
public actor BlockReader {
    static let block = 256 * 1024
    static let maxAhead = 16

    public nonisolated let size: Int64
    private let client: NFSClient
    private let file: NFSClient.File
    private var blocks: [Int64: Task<Data, Error>] = [:]
    private var recent: [Int64] = []
    private var last: Int64 = -2
    private(set) var ahead = 0

    public init(client: NFSClient, path: String) async throws {
        self.client = client
        size = try await client.stat(path).size
        file = try await client.open(path)
    }

    public func read(at offset: Int64, count: Int) async throws -> Data {
        var out = Data()
        while out.count < count, offset + Int64(out.count) < size {
            let at = offset + Int64(out.count)
            let index = at / Int64(Self.block)
            if index != last {
                ahead = index == last + 1 ? min(max(1, ahead * 2), Self.maxAhead) : 0
                last = index
                for next in stride(from: index + 1, through: index + Int64(ahead), by: 1) where next * Int64(Self.block) < size { _ = fetch(next) }
            }
            let data: Data
            do { data = try await fetch(index).value } catch {
                blocks[index] = nil
                throw error
            }
            let from = Int(at - index * Int64(Self.block))
            guard from < data.count else { break }
            out += data.dropFirst(from).prefix(count - out.count)
        }
        return out
    }

    private func fetch(_ index: Int64) -> Task<Data, Error> {
        recent.removeAll { $0 == index }
        recent.append(index)
        if let task = blocks[index] { return task }
        let task = Task { [client, file] in try await client.read(file, at: index * Int64(Self.block), count: Self.block) }
        blocks[index] = task
        while recent.count > Self.maxAhead * 2 { blocks[recent.removeFirst()] = nil }
        return task
    }

    deinit {
        // Reads queued before this keep the order on the connection's queue only if awaited first.
        let (client, file, pending) = (client, file, Array(blocks.values))
        Task {
            for task in pending { _ = try? await task.value }
            try? await client.close(file)
        }
    }
}

/// Live connections, one per share; callers that arrive while one is opening wait for it.
public actor NFSPool {
    public static let shared = NFSPool()
    private var open: [UUID: (share: Share, task: Task<NFSClient, Error>)] = [:]

    public func client(for share: Share) async throws -> NFSClient {
        if let entry = open[share.id], entry.share.connectsLike(share) { return try await entry.task.value }
        drop(share.id)
        let task = Task { try await NFSClient.connect(to: share) }
        open[share.id] = (share, task)
        do { return try await task.value } catch {
            if open[share.id]?.task == task { open[share.id] = nil }
            throw error
        }
    }

    /// Runs `body`, reconnecting once if the connection turns out to be dead, or its root handle outdated by a change on the server.
    public func run<T: Sendable>(_ share: Share, _ body: @Sendable (NFSClient) async throws -> T) async throws -> T {
        let client = try await client(for: share)
        do { return try await body(client) } catch let error as NFSError where error.kind == .unreachable || error.code == ESTALE {
            // Someone else may have replaced it meanwhile: leave theirs alone.
            if let current = try? await open[share.id]?.task.value, current === client { drop(share.id) }
            return try await body(self.client(for: share))
        }
    }

    /// The next caller gets a new connection. Whoever is using this one, like a film that's playing, keeps it.
    public func drop(_ id: UUID) { open[id] = nil }

    public func dropAll() { open = [:] }
}
