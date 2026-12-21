#if os(macOS)
import AppKit
import NFSKit
import Synchronization

/// macOS has an NFS client in the kernel: mounting on a folder the user owns needs no root,
/// and Finder and every app see a normal disk.
enum Mounter {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func mountPoint(_ share: Share) -> URL {
        let safe = share.name.replacing("/", with: "-").replacing(":", with: "-").trimmingPrefix { $0 == "." } // "..." must not become "..", the folder above
        return URL.homeDirectory.appending(path: "LiquidNFS").appending(path: safe.isEmpty ? share.id.uuidString : String(safe))
    }

    /// Returns the protocol in use, like "NFSv4.1", or nil when the share was mounted already.
    static func mount(_ share: Share, version: Int, servedPath: String) async throws -> String? {
        let point = mountPoint(share)
        let host = share.host.contains(":") ? "[\(share.host)]" : share.host
        guard !host.hasPrefix("-") else { throw Failure(errorDescription: String(localized: "Server unreachable")) }

        var tries: [(vers: String, path: String)] = []
        if version >= 4 { tries = [("4.1", servedPath), ("4.0", servedPath)] }
        if version == 3 || share.version == .auto { tries.append(("3", share.export)) }

        if let source = mountedSource(at: point) {
            guard tries.contains(where: { "\(host):\($0.path)" == source }) else {
                throw Failure(errorDescription: String(localized: "Another disk is already mounted at \(point.path)."))
            }
            if try await isStuck(share) {
                // By force only if the user says so: a program may still have something to write.
                do { try await unmount(share, timeout: 20) } catch { throw Stuck(errorDescription: String(localized: "“\(share.name)” got stuck while the Mac slept.")) }
            } else if mountedSource(at: point) != nil { return nil } // or macOS let go of it meanwhile
        }
        try FileManager.default.createDirectory(at: point, withIntermediateDirectories: true)

        var message = ""
        for attempt in tries {
            // Hard mount, so a hiccup never loses writes, but a server gone for a minute is let go.
            var options = ["vers=\(attempt.vers)", "tcp", "intr", "deadtimeout=60", "retrycnt=0", "rwsize=131072", "readahead=64", "nosuid", "nodev"]
            if attempt.vers == "3" { options.append("locallocks") }
            if share.port > 0 { options.append("port=\(share.port)") }
            if share.mountPort > 0, attempt.vers == "3" { options.append("mountport=\(share.mountPort)") }
            if share.readOnly { options.append("rdonly") }
            let result = try await run("/sbin/mount_nfs", ["-o", options.joined(separator: ","), "\(host):\(attempt.path)", point.path], timeout: 60)
            if result.status == 0 { return "NFSv\(attempt.vers)" }
            if message.isEmpty { message = result.output } // the preferred version's, the rest are long shots
        }
        rmdir(point.path)
        throw NFSError(code: EIO, message: message.isEmpty ? String(localized: "macOS couldn't mount the share.") : message)
    }

    /// Without a `timeout` it takes as long as macOS needs to send what's still unsaved.
    static func unmount(_ share: Share, force: Bool = false, timeout: Double? = nil) async throws {
        let point = mountPoint(share)
        guard mountedSource(at: point) != nil else { return }
        let result = try await run("/sbin/umount", (force ? ["-f"] : []) + [point.path], timeout: timeout)
        guard result.status == 0 || mountedSource(at: point) == nil else {
            throw Failure(errorDescription: String(localized: "“\(share.name)” is in use. Close its files and try again."))
        }
        rmdir(point.path) // never a recursive delete: if anything is still mounted here it would erase the server's files
    }

    @MainActor static func open(_ share: Share, path: String = "/") async throws {
        let url = mountPoint(share).appending(path: path)
        try await check(share, url)
        _ = try await NSWorkspace.shared.open(url, configuration: .init())
    }

    /// Throws when opening `url` gets no answer. On a stuck mount that waits forever, so another process tries, which can be killed.
    static func check(_ share: Share, _ url: URL) async throws {
        // The second try is for a server whose disks have to spin up first.
        for timeout in [8.0, 30] {
            if try await run("/usr/bin/head", ["-c", "1", url.path], timeout: timeout).status != timedOut { return }
            if try await isFailing(share) { break }
        }
        throw NotAnswering(errorDescription: String(localized: "“\(share.name)” isn't answering. Reconnecting: try again in a moment."))
    }

    struct NotAnswering: LocalizedError { let errorDescription: String? }
    /// The mount will never work again, and macOS refuses to let go of it.
    struct Stuck: LocalizedError { let errorDescription: String? }

    /// After sleep macOS can deadlock an NFSv4 mount: its recovery waits for a file lock (Spotlight takes some) that waits for
    /// the recovery. Folders still list, but no file opens, and as the server does answer, deadtimeout never ends it.
    /// Recovery that works takes a moment, so this waits before judging.
    private static func isStuck(_ share: Share) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(15)
        while try await isFailing(share) {
            if ContinuousClock.now > deadline { return true }
            try await Task.sleep(for: .seconds(1))
        }
        return false
    }

    static func isFailing(_ share: Share) async throws -> Bool {
        let result = try await run("/usr/bin/nfsstat", ["-m", mountPoint(share).path], timeout: 5)
        return result.status == timedOut || result.output.contains(/Status flags:.*(recovery|not responding|dead)/)
    }

    static func sharesChanged() {}

    /// Reads the kernel's table without touching the disk, so a dead server can't hang it.
    private static func mountedSource(at point: URL) -> String? {
        var list: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&list, MNT_NOWAIT)
        defer { free(list) }
        for i in 0..<Int(max(0, count)) {
            var fs = list![i]
            let text = { (p: UnsafeRawPointer) in String(cString: p.assumingMemoryBound(to: CChar.self)) }
            if text(&fs.f_mntonname) == point.path { return text(&fs.f_mntfromname) }
        }
        return nil
    }

    private static let timedOut: Int32 = -1

    /// Past `timeout` seconds the tool is killed and the status is `timedOut`, even if the kernel won't let go of it yet.
    private static func run(_ tool: String, _ arguments: [String], timeout: Double? = nil) async throws -> (status: Int32, output: String) {
        try await withCheckedThrowingContinuation { continuation in
            let pending = Mutex<CheckedContinuation<(status: Int32, output: String), Error>?>(continuation)
            @Sendable func finish(_ result: Result<(status: Int32, output: String), Error>) {
                pending.withLock { waiting in
                    waiting?.resume(with: result)
                    waiting = nil
                }
            }
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(filePath: tool)
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = pipe
            process.terminationHandler = { finished in
                let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                finish(.success((finished.terminationStatus, text.trimmingCharacters(in: .whitespacesAndNewlines))))
            }
            do { try process.run() } catch { return finish(.failure(error)) }
            guard let timeout else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                finish(.success((timedOut, "")))
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }
}
#endif
