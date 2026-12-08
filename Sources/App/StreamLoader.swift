import AVFoundation
import NFSKit
import UniformTypeIdentifiers

/// Feeds AVPlayer from NFS, byte range by byte range, so seeking in a long film downloads only what is watched.
final class StreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let asset = AVURLAsset(url: URL(string: "liquidnfs://stream")!)
    private let reader: BlockReader
    private let type: UTType
    private let queue = DispatchQueue(label: "stream")
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:] // only touched on `queue`, like these
    private var cancelled = false
    private var readError: Error?

    init(reader: BlockReader, type: UTType) {
        (self.reader, self.type) = (reader, type)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    /// Why the server couldn't be read, which AVFoundation replaces with an error of its own.
    var failure: Error? { queue.sync { readError } }

    /// Stops reading. Otherwise a film that was only opened for a look could be read to its end.
    func cancel() {
        asset.cancelLoading()
        queue.async { [self] in
            cancelled = true
            tasks.values.forEach { $0.cancel() }
        }
    }

    private struct Request: @unchecked Sendable { let value: AVAssetResourceLoadingRequest }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !cancelled else { return false }
        if let info = request.contentInformationRequest {
            info.contentType = type.identifier
            info.contentLength = reader.size
            info.isByteRangeAccessSupported = true
        }
        guard let data = request.dataRequest else { request.finishLoading(); return true }
        let end = data.requestsAllDataToEndOfResource ? reader.size : min(reader.size, data.requestedOffset + Int64(data.requestedLength))
        let key = ObjectIdentifier(request), box = Request(value: request)
        var at = data.requestedOffset
        tasks[key] = Task { [reader, queue] in
            do {
                while at < end, !Task.isCancelled {
                    let bytes = try await reader.read(at: at, count: Int(min(256 * 1024, end - at)))
                    guard !bytes.isEmpty else { break }
                    at += Int64(bytes.count)
                    if !Task.isCancelled { box.value.dataRequest?.respond(with: bytes) }
                }
                if !Task.isCancelled { box.value.finishLoading() }
            } catch {
                if !Task.isCancelled {
                    queue.sync { self.readError = error }
                    box.value.finishLoading(with: error)
                }
            }
            queue.async { self.tasks[key] = nil }
        }
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }
}
