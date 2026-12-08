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

    public func download(_ path: String, to url: URL, progress: Progress? = nil) async throws {
        let size = try await stat(path).size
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
            await Task.detached { try? await self.delete(temporary, isDirectory: false) }.value
            throw error
        }
    }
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

    /// Runs `body`, reconnecting once if the connection turns out to be dead.
    public func run<T: Sendable>(_ share: Share, _ body: @Sendable (NFSClient) async throws -> T) async throws -> T {
        let client = try await client(for: share)
        do { return try await body(client) } catch let error as NFSError where error.kind == .unreachable {
            // Someone else may have replaced it meanwhile: leave theirs alone.
            if let current = try? await open[share.id]?.task.value, current === client { drop(share.id) }
            return try await body(self.client(for: share))
        }
    }

    /// The next caller gets a new connection. Whoever is using this one, like a film that's playing, keeps it.
    public func drop(_ id: UUID) { open[id] = nil }

    public func dropAll() { open = [:] }
}
