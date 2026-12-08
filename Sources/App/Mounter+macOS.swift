#if os(macOS)
import AppKit
import NFSKit

/// macOS has an NFS client in the kernel: mounting on a folder the user owns needs no root,
/// and Finder and every app see a normal disk.
enum Mounter {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static func mountPoint(_ share: Share) -> URL {
        let safe = share.name.replacing("/", with: "-").replacing(":", with: "-").trimmingPrefix(".")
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
            if tries.contains(where: { "\(host):\($0.path)" == source }) { return nil }
            throw Failure(errorDescription: String(localized: "Another disk is already mounted at \(point.path)."))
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
            let result = try await run("/sbin/mount_nfs", ["-o", options.joined(separator: ","), "\(host):\(attempt.path)", point.path])
            if result.status == 0 { return "NFSv\(attempt.vers)" }
            if message.isEmpty { message = result.output } // the preferred version's, the rest are long shots
        }
        rmdir(point.path)
        throw NFSError(code: EIO, message: message.isEmpty ? String(localized: "macOS couldn't mount the share.") : message)
    }

    static func unmount(_ share: Share) async throws {
        let point = mountPoint(share)
        guard mountedSource(at: point) != nil else { return }
        let result = try await run("/sbin/umount", [point.path])
        guard result.status == 0 else {
            throw Failure(errorDescription: String(localized: "“\(share.name)” is in use. Close its files and try again."))
        }
        rmdir(point.path) // never a recursive delete: if anything is still mounted here it would erase the server's files
    }

    @MainActor static func open(_ share: Share, path: String = "/") async throws {
        _ = try await NSWorkspace.shared.open(mountPoint(share).appending(path: path), configuration: .init())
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

    private static func run(_ tool: String, _ arguments: [String]) async throws -> (status: Int32, output: String) {
        try await withCheckedThrowingContinuation { done in
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(filePath: tool)
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = pipe
            process.terminationHandler = { finished in
                let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                done.resume(returning: (finished.terminationStatus, text.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
    }
}
#endif
