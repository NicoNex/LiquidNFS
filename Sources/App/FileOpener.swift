#if os(iOS)
import AVKit
import NFSKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Opens a file from the list: video and sound stream straight from the server, the rest is downloaded and previewed.
@MainActor @Observable
final class FileOpener {
    struct Stream: Identifiable { let id = UUID(); let player: AVPlayer; let loader: StreamLoader }

    var preview: URL?
    var stream: Stream?
    var failure: String?
    private(set) var progress: Progress?
    @ObservationIgnored private var task: Task<Void, Never>?

    func open(_ share: Share, _ path: String, _ entry: NFSEntry) {
        guard !Demo.isOn else { return }
        cancel()
        let type = UTType(filenameExtension: (path as NSString).pathExtension)
        let progress = Progress(totalUnitCount: max(entry.size, 1))
        self.progress = progress
        task = Task {
            defer { if !Task.isCancelled { self.progress = nil } }
            do {
                let client = try await NFSPool.shared.client(for: share)
                if let type, AVURLAsset.audiovisualContentTypes.contains(type) {
                    let loader = StreamLoader(reader: try await BlockReader(client: client, path: path), type: type)
                    try Task.checkCancellation()
                    try? AVAudioSession.sharedInstance().setCategory(.playback)
                    stream = Stream(player: AVPlayer(playerItem: AVPlayerItem(asset: loader.asset)), loader: loader)
                    stream?.player.play()
                } else {
                    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let url = folder.appending(path: entry.name)
                    do { try await client.download(path, to: url, progress: progress) } catch {
                        try? FileManager.default.removeItem(at: folder)
                        throw error
                    }
                    preview = url
                }
            } catch is CancellationError {
            } catch { failure = error.localizedDescription }
        }
    }

    func cancel() {
        progress?.cancel()
        task?.cancel()
        progress = nil
    }

    func closePreview(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

struct FileOpenerPresenter: ViewModifier {
    @Bindable var opener: FileOpener

    func body(content: Content) -> some View {
        content
            .quickLookPreview($opener.preview)
            .onChange(of: opener.preview) { old, new in if new == nil, let old { opener.closePreview(old) } }
            .fullScreenCover(item: $opener.stream) { stream in
                VideoPlayer(player: stream.player).ignoresSafeArea().background(.black)
                    .overlay(alignment: .topLeading) {
                        Button("Done", systemImage: "xmark") { opener.stream = nil }
                            .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large).padding()
                    }
                    .onDisappear { stream.player.pause() }
            }
            .alert(opener.failure ?? "", isPresented: Binding { opener.failure != nil } set: { if !$0 { opener.failure = nil } }) { Button("OK") {} }
            .safeAreaInset(edge: .bottom) {
                if let progress = opener.progress {
                    HStack(spacing: 14) {
                        ProgressView(progress).progressViewStyle(.circular).labelsHidden()
                        Text("Opening…").fontWeight(.semibold)
                        Button("Cancel", systemImage: "xmark") { opener.cancel() }.labelStyle(.iconOnly)
                    }
                    .padding(.horizontal, 20).frame(minHeight: 50)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.bouncy, value: opener.progress == nil)
    }
}

/// Feeds AVPlayer from NFS, byte range by byte range, so seeking in a long film downloads only what is watched.
final class StreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    let asset = AVURLAsset(url: URL(string: "liquidnfs://stream")!)
    private let reader: BlockReader
    private let type: UTType
    private let queue = DispatchQueue(label: "stream")
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:] // only touched on `queue`

    init(reader: BlockReader, type: UTType) {
        (self.reader, self.type) = (reader, type)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
    }

    private struct Request: @unchecked Sendable { let value: AVAssetResourceLoadingRequest }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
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
            } catch { if !Task.isCancelled { box.value.finishLoading(with: error) } }
            queue.async { self.tasks[key] = nil }
        }
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        tasks.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }
}
#endif
