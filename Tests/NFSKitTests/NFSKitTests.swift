import Foundation
import Testing
@testable import NFSKit
import CNFS

@Test func v4PathsDropLeadingFolders() {
    #expect(NFSClient.v4Candidates("/srv/nfs4/media") == ["/srv/nfs4/media", "/nfs4/media", "/media"])
    #expect(NFSClient.v4Candidates("/") == ["/"])
}

@Test func errorsReadLikeErrors() {
    #expect(NFSError(code: 13, message: "mount failed: MNT3ERR_ACCES").kind == .denied)
    #expect(NFSError(code: 5, message: "RPC Packet not accepted by the server").kind == .denied)
    #expect(NFSError(code: 2, message: "NFS4ERR_NOENT").kind == .notFound)
    #expect(NFSError(code: 5, message: "Connection timed out").kind == .unreachable)
    #expect(NFSError(code: 14, message: "RPC ERROR: Failed to reconnect async").kind == .unreachable)
    #expect(NFSError(code: 5, message: "Remote side closed connection for socket fd 9").kind == .unreachable)
    // Names of files must not be taken for errors.
    #expect(NFSError(code: 2, message: "Lookup of /Closed deals/Permission denied timeout.pdf failed").kind == .notFound)
    #expect(NFSError(code: 5, message: "Lookup of /Closed deals/Permission slip.pdf failed").kind == .other)
}

@Test func sharesKeepTheirConnectionOnlyWhenTheServerIsTheSame() {
    var a = Share(); a.host = "nas"; a.export = "/a"
    var b = a; b.name = "Renamed"; b.mounted = true
    #expect(a.connectsLike(b))
    b.libnfs = "timeo=150"
    #expect(!a.connectsLike(b) && a.mountsLike(b))
    b.export = "/b"
    #expect(!a.connectsLike(b) && !a.mountsLike(b))
}

/// `make test-nfs` starts a server on this port and sets the variable.
@Test(.enabled(if: ["NFS_TEST_PORT", "NFS_TEST_ROOT"].allSatisfy { ProcessInfo.processInfo.environment[$0] != nil }))
func roundTripAgainstARealServer() async throws {
    var share = Share()
    share.host = "127.0.0.1"; share.export = "/"; share.version = .v3
    share.port = Int(ProcessInfo.processInfo.environment["NFS_TEST_PORT"]!)!
    let nfs = try await NFSClient.connect(to: share)

    let dir = "/t-\(UUID().uuidString)"
    try await nfs.makeDirectory(dir)
    let local = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let bytes = Data((0..<3_300_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
    try bytes.write(to: local)

    try await nfs.upload(local, to: dir + "/a.bin")
    #expect(try await nfs.list(dir).map(\.name) == ["a.bin"])
    #expect(try await nfs.stat(dir + "/a.bin").size == Int64(bytes.count))

    // Saving over a file keeps its permissions.
    let root = ProcessInfo.processInfo.environment["NFS_TEST_ROOT"]!
    let script = root + dir + "/a.bin"
    try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: script)
    // And saving through a link changes what it points to.
    try FileManager.default.createSymbolicLink(atPath: root + dir + "/link", withDestinationPath: "a.bin")
    try await nfs.upload(local, to: dir + "/link")
    #expect(try FileManager.default.attributesOfItem(atPath: script)[.posixPermissions] as? Int == 0o750)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root + dir + "/link") == "a.bin")
    #expect(try await nfs.list(dir).first { $0.name == "link" }?.size == Int64(bytes.count))
    try await nfs.delete(dir + "/link")

    // Links that leave the share are refused rather than written somewhere else.
    try FileManager.default.createSymbolicLink(atPath: root + dir + "/out", withDestinationPath: "../../../outside")
    await #expect(throws: NFSError.self) { try await nfs.upload(local, to: dir + "/out") }
    try await nfs.delete(dir + "/out")

    // Deleting a folder deletes the links in it, not what they point to.
    try await nfs.makeDirectory(dir + "/doomed")
    try FileManager.default.createSymbolicLink(atPath: root + dir + "/doomed/up", withDestinationPath: "..")
    #expect(try await nfs.list(dir + "/doomed").first?.isDirectory == true)
    try await nfs.delete(dir + "/doomed", recursive: true)
    #expect(try await nfs.list(dir).map(\.name) == ["a.bin"])

    // Whole folders go both ways, beside what is already there rather than over it.
    let tree = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: tree.appending(path: "Album/Inner"), withIntermediateDirectories: true)
    try bytes.prefix(1000).write(to: tree.appending(path: "Album/Inner/p.jpg"))
    try await nfs.copy(tree.appending(path: "Album"), into: dir)
    try await nfs.copy(tree.appending(path: "Album"), into: dir)
    #expect(try await Set(nfs.list(dir).map(\.name)) == ["a.bin", "Album", "Album 2"])
    let out = try await nfs.copy(dir + "/Album", into: tree)
    #expect(out.lastPathComponent == "Album 2")
    #expect(try Data(contentsOf: out.appending(path: "Inner/p.jpg")) == bytes.prefix(1000))
    await #expect(throws: NFSError.self) { try await nfs.move(dir + "/Album", to: dir + "/Album 2") }
    try await nfs.delete(dir + "/Album", recursive: true)
    try await nfs.delete(dir + "/Album 2", recursive: true)

    let back = local.appendingPathExtension("back")
    try await nfs.download(dir + "/a.bin", to: back)
    #expect(try Data(contentsOf: back) == bytes)

    let reader = try await BlockReader(client: nfs, path: dir + "/a.bin")
    #expect(try await reader.read(at: 250_000, count: 1_000_000) == bytes[250_000..<1_250_000])
    #expect(await reader.ahead > 1)
    #expect(try await reader.read(at: Int64(bytes.count) - 10, count: 100) == bytes.suffix(10))

    // An empty file counts as copied, or the folder it's in would never reach 100%.
    let empty = local.appendingPathExtension("empty"), progress = Progress()
    try Data().write(to: empty)
    try await nfs.upload(empty, to: dir + "/empty", progress: progress)
    #expect(progress.fractionCompleted == 1)
    try await nfs.delete(dir + "/empty")

    // Changing only the case works, whether or not the server minds it.
    try await nfs.move(dir + "/a.bin", to: dir + "/A.bin")
    #expect(try await nfs.list(dir).map(\.name) == ["A.bin"])
    // Tried again after its answer got lost, a move that worked isn't a clash.
    try await nfs.move(dir + "/a.bin", to: dir + "/A.bin")
    try await nfs.move(dir + "/A.bin", to: dir + "/b.bin")
    try await nfs.move(dir + "/A.bin", to: dir + "/b.bin")
    try await nfs.delete(dir + "/b.bin")
    try await nfs.delete(dir)
    await #expect(throws: NFSError.self) { try await nfs.stat(dir) }
    #expect(try await nfs.capacity().total >= 0)
}

@Test func sharesSavedByTheFirstVersionStillLoad() throws {
    let saved = #"[{"id":"00000000-0000-0000-0000-000000000001","name":"media","host":"nas","export":"/a","version":"v3","port":0,"readOnly":false,"mounted":true}]"#
    let share = try JSONDecoder().decode([Share].self, from: Data(saved.utf8))[0]
    #expect(share.showsThumbnails)
}

@Test func copiesGetTheFirstFreeName() async {
    let taken: Set = ["a.jpg", "a 2.jpg", "notes"]
    #expect(await freeName("a.jpg") { taken.contains($0) } == "a 3.jpg")
    #expect(await freeName("notes") { taken.contains($0) } == "notes 2")
    #expect(await freeName("b.jpg") { taken.contains($0) } == "b.jpg")
}

@Test func libnfsTuningKeepsOnlyWholeNumbersLibnfsAccepts() {
    let parsed = LibnfsOption.parse("dircache=0&version=3&timeo=150&retrans=&timeo2=1")
    #expect(parsed == [.dircache: "0", .timeo: "150"])
    #expect(LibnfsOption.format(parsed) == "timeo=150&dircache=0")
    #expect(LibnfsOption.format([:]) == nil)
    #expect(!LibnfsOption.timeo.isValid("50") && LibnfsOption.timeo.isValid("100") && LibnfsOption.timeo.isValid(""))
    #expect(!LibnfsOption.autoreconnect.isValid("-1") && LibnfsOption.autoreconnect.isValid("0"))
    #expect(!LibnfsOption.timeo.isValid("99999999") && !LibnfsOption.retrans.isValid("1.5"))
    #expect(LibnfsOption.parse("timeo=50&rsize=4096") == [.rsize: "4096"])
}

@Test func libnfsTuningReachesTheContext() throws {
    let nfs = try #require(nfs_init_context())
    defer { nfs_destroy_context(nfs) }
    #expect(NFSClient.applyTuning("timeo=150&dircache=0", nfs) == 0)
    #expect(nfs_get_timeout(nfs) == 15_000)
    #expect(NFSClient.applyTuning(nil, nfs) == 0)
}

@Test func defaultNamesFollowTheExportOrTheServer() {
    var share = Share(); share.host = "nas"; share.export = "/volume1/media"
    #expect(share.defaultName == "media")
    share.export = "/"
    #expect(share.defaultName == "nas")
}
