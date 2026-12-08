import FileProvider
import ImageIO
import NFSKit
import UniformTypeIdentifiers

/// Puts a share in the Files app. Each mounted share is one domain.
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension, NSFileProviderThumbnailing, @unchecked Sendable {
    let domain: NSFileProviderDomain
    private let store: NodeStore?

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        store = try? NodeStore(url: ShareStore.folder.appending(path: "files-\(domain.identifier.rawValue).sqlite"))
        super.init()
    }

    func invalidate() {
        guard let id = UUID(uuidString: domain.identifier.rawValue) else { return }
        Task { await NFSPool.shared.drop(id) }
    }

    // MARK: Plumbing

    func share() throws -> Share {
        guard let share = ShareStore.load().first(where: { $0.id.uuidString == domain.identifier.rawValue }) else { throw NSFileProviderError(.notAuthenticated) }
        return share
    }

    func nodes() throws -> NodeStore {
        guard let store else { throw NSFileProviderError(.cannotSynchronize) }
        return store
    }

    func nfs<T: Sendable>(_ body: @Sendable (NFSClient) async throws -> T) async throws -> T {
        do { return try await NFSPool.shared.run(share(), body) } catch let error as NFSError where error.whileConnecting {
            // Even "not found" here means the share, not a file: files must not be reported as deleted.
            throw NSFileProviderError(error.kind == .denied ? .notAuthenticated : .serverUnreachable)
        }
    }

    func node(_ identifier: NSFileProviderItemIdentifier) throws -> Node {
        let id = identifier == .rootContainer ? Node.root : Int64(identifier.rawValue) ?? -1
        guard let node = try nodes().node(id) else { throw NSFileProviderError(.noSuchItem) }
        return node
    }

    func path(_ node: Node) throws -> String {
        guard let path = try nodes().path(node.id) else { throw NSFileProviderError(.noSuchItem) }
        return path
    }

    func item(_ node: Node) throws -> Item { Item(node: node, readOnly: try share().readOnly) }

    /// What the server has now at `path`, or nil.
    private func existing(_ path: String) async throws -> NFSEntry? {
        do { return try await nfs { try await $0.stat(path) } } catch let error as NFSError where error.kind == .notFound { return nil }
    }

    static func translate(_ error: Error) -> Error {
        guard let error = error as? NFSError else {
            return error is CancellationError ? CocoaError(.userCancelled) : error
        }
        return switch error.kind {
        case .unreachable: NSFileProviderError(.serverUnreachable)
        case .notFound: NSFileProviderError(.noSuchItem)
        case .exists: NSFileProviderError(.filenameCollision)
        case .denied: CocoaError(.fileReadNoPermission)
        case .readOnly: CocoaError(.fileWriteVolumeReadOnly)
        case .other: switch error.code {
            case ENOTEMPTY: NSFileProviderError(.directoryNotEmpty)
            case ENOSPC, EDQUOT: NSFileProviderError(.insufficientQuota)
            default: NSFileProviderError(.cannotSynchronize)
            }
        }
    }

    /// Apple's completion handlers may be called from anywhere but aren't marked so.
    struct Box<T>: @unchecked Sendable { let value: T }

    private func start<T>(_ work: @escaping @Sendable (Progress) async throws -> T, _ done: @escaping (Result<T, Error>) -> Void) -> Progress {
        let done = Box(value: done), progress = Progress(totalUnitCount: 1)
        let task = Task {
            do { done.value(.success(try await work(progress))) } catch { done.value(.failure(Self.translate(error))) }
        }
        progress.cancellationHandler = { task.cancel() }
        return progress
    }

    // MARK: Reading

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest, completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        start({ _ in try self.item(self.node(identifier)) }) { result in
            switch result {
            case .success(let item): completionHandler(item, nil)
            case .failure(let error): completionHandler(nil, error)
            }
        }
    }

    func fetchContents(for identifier: NSFileProviderItemIdentifier, version: NSFileProviderItemVersion?, request: NSFileProviderRequest, completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        start({ progress -> (URL, Item) in
            let node = try self.node(identifier), path = try self.path(node)
            guard let folder = try NSFileProviderManager(for: self.domain)?.temporaryDirectoryURL() else { throw NSFileProviderError(.cannotSynchronize) }
            let url = folder.appending(path: UUID().uuidString)
            do {
                let entry = try await self.nfs { nfs in
                    let entry = try await nfs.stat(path) // before reading: if it changes meanwhile, the old version asks for a refresh
                    try await nfs.download(path, to: url, progress: progress)
                    return entry
                }
                return (url, try self.item(self.nodes().upsert(entry, in: node.parent)))
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }) { result in
            switch result {
            case .success(let (url, item)): completionHandler(url, item, nil)
            case .failure(let error): completionHandler(nil, nil, error)
            }
        }
    }

    func enumerator(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        if identifier == .trashContainer { throw NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError) }
        return Enumerator(owner: self, identifier: identifier)
    }

    // MARK: Writing

    func createItem(basedOn template: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?, options: NSFileProviderCreateItemOptions, request: NSFileProviderRequest, completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let parent = template.parentItemIdentifier, name = template.filename
        let isFolder = template.contentType?.conforms(to: .folder) == true
        let mayExist = options.contains(.mayAlreadyExist)
        return start({ progress -> Item in
            let folder = try self.node(parent)
            let path = (try self.path(folder) as NSString).appendingPathComponent(name)
            if let found = try await self.existing(path) {
                // Only take it for the same file if it could be; otherwise the system keeps both.
                let size = try url?.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init)
                guard mayExist, found.isDirectory == isFolder, isFolder || size == nil || size == found.size else { throw NSFileProviderError(.filenameCollision) }
            } else {
                try await self.nfs { nfs in
                    if isFolder { try await nfs.makeDirectory(path) } else if let url { try await nfs.upload(url, to: path, progress: progress) } else {
                        try await nfs.close(nfs.open(path, flags: O_WRONLY | O_CREAT))
                    }
                }
            }
            let entry = try await self.nfs { try await $0.stat(path) }
            return try self.item(self.nodes().upsert(entry, in: folder.id))
        }) { result in
            switch result {
            case .success(let item): completionHandler(item, [], false, nil)
            case .failure(let error): completionHandler(nil, [], false, error)
            }
        }
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields, contents url: URL?, options: NSFileProviderModifyItemOptions, request: NSFileProviderRequest, completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let identifier = item.itemIdentifier, parent = item.parentItemIdentifier, name = item.filename
        let base = baseVersion.contentVersion
        let moved = changedFields.contains(.filename) || changedFields.contains(.parentItemIdentifier)
        let upload = changedFields.contains(.contents) ? url : nil
        return start({ progress -> (Item, Bool) in
            var conflicted = false
            var node = try self.node(identifier)
            var path = try self.path(node)
            let now = try await self.nfs { [path] in try await $0.stat(path) }
            if let upload {
                if Item.contentVersion(now) != base, base != NSFileProviderItemVersion.beforeFirstSyncComponent {
                    // Someone else changed it too. Keep both: theirs stays, ours goes beside it.
                    conflicted = true
                    let file = path as NSString
                    let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)).replacing(":", with: ".")
                    let copy = "\(file.deletingPathExtension) (\(stamp))" + (file.pathExtension.isEmpty ? "" : ".\(file.pathExtension)")
                    try await self.nfs { try await $0.upload(upload, to: copy, progress: progress) }
                } else {
                    try await self.nfs { [path] in try await $0.upload(upload, to: path, progress: progress) }
                }
            }
            if moved {
                let folder = try self.node(parent)
                let target = (try self.path(folder) as NSString).appendingPathComponent(name)
                // Differing only in case may be the very same file on a case-insensitive server.
                if target.lowercased() != path.lowercased(), try await self.existing(target) != nil { throw NSFileProviderError(.filenameCollision) }
                if target != path {
                    try await self.nfs { [path] in try await $0.rename(path, to: target) }
                    try self.nodes().move(node.id, to: folder.id, name: name)
                }
                path = target
            }
            node = try self.node(identifier)
            let entry = try await self.nfs { [path] in try await $0.stat(path) }
            return (try self.item(self.nodes().upsert(entry, in: node.parent)), conflicted)
        }) { result in
            switch result {
            case .success(let (item, conflicted)): completionHandler(item, [], conflicted, nil) // after a conflict, read theirs back
            case .failure(let error): completionHandler(nil, [], false, error)
            }
        }
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion: NSFileProviderItemVersion, options: NSFileProviderDeleteItemOptions, request: NSFileProviderRequest, completionHandler: @escaping (Error?) -> Void) -> Progress {
        let recursive = options.contains(.recursive)
        return start({ _ in
            let node: Node
            do { node = try self.node(identifier) } catch { return } // already gone
            let path = try self.path(node)
            guard path != "/" else { throw CocoaError(.fileWriteNoPermission) }
            do {
                try await self.nfs { try await Self.delete(path, isDirectory: node.entry.isDirectory, recursive: recursive, $0) }
            } catch let error as NFSError where error.kind == .notFound {}
            try self.nodes().markGone(node.id)
        }) { (result: Result<Void, Error>) in
            if case .failure(let error) = result { completionHandler(error) } else { completionHandler(nil) }
        }
    }

    private static func delete(_ path: String, isDirectory: Bool, recursive: Bool, _ nfs: NFSClient) async throws {
        if isDirectory, recursive {
            for entry in try await nfs.list(path) {
                try Task.checkCancellation()
                try await delete((path as NSString).appendingPathComponent(entry.name), isDirectory: entry.isDirectory, recursive: true, nfs)
            }
        }
        try await nfs.delete(path, isDirectory: isDirectory)
    }

    // MARK: Thumbnails

    func fetchThumbnails(for identifiers: [NSFileProviderItemIdentifier], requestedSize size: CGSize, perThumbnailCompletionHandler: @escaping (NSFileProviderItemIdentifier, Data?, Error?) -> Void, completionHandler: @escaping (Error?) -> Void) -> Progress {
        let each = Box(value: perThumbnailCompletionHandler)
        return start({ _ in
            for identifier in identifiers {
                try Task.checkCancellation()
                each.value(identifier, try? await self.thumbnail(identifier, max(size.width, size.height)), nil)
            }
        }) { (result: Result<Void, Error>) in
            if case .failure(let error) = result { completionHandler(error) } else { completionHandler(nil) }
        }
    }

    /// Cameras put a preview at the start of the photo: usually that's all that has to cross the network.
    private func thumbnail(_ identifier: NSFileProviderItemIdentifier, _ side: CGFloat) async throws -> Data? {
        let node = try node(identifier), path = try path(node)
        guard UTType(filenameExtension: (path as NSString).pathExtension)?.conforms(to: .image) == true else { return nil }
        func read(_ count: Int) async throws -> Data {
            try await nfs { nfs in
                let file = try await nfs.open(path)
                let data = try? await nfs.read(file, at: 0, count: count)
                try await nfs.close(file)
                return data ?? Data()
            }
        }
        func make(_ data: Data, _ always: Bool) -> Data? {
            let options: [CFString: Any] = [
                kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceCreateThumbnailFromImageAlways: always]
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  always || CGImageSourceGetStatus(source) != .statusInvalidData,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let out = NSMutableData()
            guard let target = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(target, image, nil)
            return CGImageDestinationFinalize(target) ? out as Data : nil
        }
        if let embedded = make(try await read(128 * 1024), false) { return embedded }
        // shortcut: whole photo in memory, so big ones get no preview; stream them if that's ever missed
        guard node.entry.size < 6_000_000 else { return nil }
        return make(try await read(Int(node.entry.size)), true)
    }
}

// MARK: -

final class Item: NSObject, NSFileProviderItem {
    private let node: Node
    private let readOnly: Bool

    init(node: Node, readOnly: Bool) { (self.node, self.readOnly) = (node, readOnly) }

    static func identifier(_ id: Int64) -> NSFileProviderItemIdentifier { id == Node.root ? .rootContainer : .init(String(id)) }
    static func contentVersion(_ entry: NFSEntry) -> Data { Data("\(Int64(entry.modified.timeIntervalSince1970 * 1000))-\(entry.size)".utf8) }

    var itemIdentifier: NSFileProviderItemIdentifier { Self.identifier(node.id) }
    var parentItemIdentifier: NSFileProviderItemIdentifier { node.id == Node.root ? .rootContainer : Self.identifier(node.parent) }
    var filename: String { node.id == Node.root ? "/" : node.entry.name }
    var contentType: UTType {
        node.entry.isDirectory ? .folder : UTType(filenameExtension: (filename as NSString).pathExtension) ?? .data
    }
    var documentSize: NSNumber? { node.entry.isDirectory ? nil : NSNumber(value: node.entry.size) }
    var contentModificationDate: Date? { node.id == Node.root ? nil : node.entry.modified }
    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: node.entry.isDirectory ? Data("folder".utf8) : Self.contentVersion(node.entry), metadataVersion: Data("\(node.parent)/\(node.entry.name)/\(readOnly)".utf8))
    }
    var capabilities: NSFileProviderItemCapabilities {
        var can: NSFileProviderItemCapabilities = [.allowsReading, .allowsContentEnumerating]
        if !readOnly {
            can.formUnion([.allowsWriting, .allowsAddingSubItems])
            if node.id != Node.root { can.formUnion([.allowsRenaming, .allowsReparenting, .allowsDeleting]) }
        }
        return can
    }
}

/// NFS can't tell us about changes, so finding them means listing the folder again.
final class Enumerator: NSObject, NSFileProviderEnumerator, @unchecked Sendable {
    private let owner: FileProviderExtension
    private let identifier: NSFileProviderItemIdentifier
    private var task: Task<Void, Never>?

    init(owner: FileProviderExtension, identifier: NSFileProviderItemIdentifier) { (self.owner, self.identifier) = (owner, identifier) }

    func invalidate() { task?.cancel() }

    private var now: NSFileProviderSyncAnchor { .init(Data(String(Date().timeIntervalSince1970).utf8)) }

    private func list(_ id: Int64) async throws -> [Item] {
        guard let path = try owner.nodes().path(id) else { throw NSFileProviderError(.noSuchItem) }
        let entries = try await owner.nfs { try await $0.list(path) }.filter { !$0.name.hasPrefix(".liquidnfs-") }
        let readOnly = try owner.share().readOnly // once: it reads a file
        return try owner.nodes().replaceChildren(of: id, with: entries).map { Item(node: $0, readOnly: readOnly) }
    }

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let observer = FileProviderExtension.Box(value: observer)
        task = Task {
            do {
                // The working set starts empty; folders join it once someone opens them.
                if identifier != .workingSet {
                    let node = try owner.node(identifier)
                    if node.entry.isDirectory { observer.value.didEnumerate(try await list(node.id)) }
                }
                observer.value.finishEnumerating(upTo: nil)
            } catch { observer.value.finishEnumeratingWithError(FileProviderExtension.translate(error)) }
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        let observer = FileProviderExtension.Box(value: observer)
        task = Task {
            do {
                let next = now // taken first, so nothing that changes during the listing slips between two anchors
                let since = Double(String(decoding: anchor.rawValue, as: UTF8.self)) ?? 0
                let folder = identifier == .workingSet ? nil : try owner.node(identifier).id
                for id in try folder.map({ [$0] }) ?? owner.nodes().listedFolders() {
                    if folder == nil, try owner.nodes().path(id) == nil { continue } // its parent is gone
                    do { observer.value.didUpdate(try await list(id)) } catch let error as NFSError where error.kind == .notFound && folder == nil {
                        try owner.nodes().markGone(id)
                    }
                }
                let gone = try owner.nodes().gone(since: since, in: folder)
                if !gone.isEmpty { observer.value.didDeleteItems(withIdentifiers: gone.map(Item.identifier)) }
                observer.value.finishEnumeratingChanges(upTo: next, moreComing: false)
            } catch { observer.value.finishEnumeratingWithError(FileProviderExtension.translate(error)) }
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) { completionHandler(now) }
}
