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
#endif
