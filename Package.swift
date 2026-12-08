// swift-tools-version: 6.2
import PackageDescription

let libnfsFolders = ["mount", "nfs", "nfs4", "nlm", "nsm", "portmap", "rquota"]

let package = Package(
    name: "LiquidNFS",
    defaultLocalization: "en",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "NFSKit", targets: ["NFSKit"])],
    targets: [
        .target(
            name: "CNFS",
            sources: ["shim.c"]
                + ["init", "krb5-wrapper", "libnfs", "libnfs-sync", "libnfs-zdr", "multithreading", "nfs_v3", "nfs_v4", "pdu", "socket"]
                    .map { "libnfs/lib/\($0).c" }
                + libnfsFolders.flatMap { ["libnfs/\($0)/\($0).c", "libnfs/\($0)/libnfs-raw-\($0).c"] }
                + ["libnfs/nfs/nfsacl.c"],
            cSettings: [
                .define("HAVE_CONFIG_H"),
                .headerSearchPath("."),
                .headerSearchPath("libnfs/include"),
                .headerSearchPath("libnfs/include/nfsc"),
                .disableWarning("shorten-64-to-32"), // libnfs narrows short lengths and microseconds, harmlessly
            ] + libnfsFolders.map { .headerSearchPath("libnfs/\($0)") }
        ),
        .target(name: "NFSKit", dependencies: ["CNFS"]),
        .executableTarget(name: "LiquidNFS", dependencies: ["NFSKit"], path: "Sources/App"),
        .testTarget(name: "NFSKitTests", dependencies: ["NFSKit"]),
    ]
)
