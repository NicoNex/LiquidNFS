import AVKit
import NFSKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Opens and changes files from the list. On iOS video and sound stream straight from the server and the rest is
/// downloaded to be previewed; on the Mac the share is mounted, so the preview reads the file where it is.
@MainActor @Observable
final class FileOpener {
    struct Stream: Identifiable { let id = UUID(); let player: AVPlayer; let loader: StreamLoader }

    var preview: URL?
    var stream: Stream?
    /// The download of the file asked for last: a newer one replaces it.
    @ObservationIgnored private var opening: Transfers.Job?
    #if os(macOS)
    @ObservationIgnored private var checking: Task<Void, Never>?
    #endif

    func open(_ share: Share, _ path: String, _ entry: NFSEntry) {
        guard !Demo.isOn else { return }
        #if os(macOS)
        let url = Mounter.mountPoint(share).appending(path: path)
        checking?.cancel()
        checking = Task {
            do {
                try await Mounter.check(share, url)
                if !Task.isCancelled { preview = url }
            } catch {
                if !Task.isCancelled { AppModel.shared.report(error) }
            }
        }
        #else
        let type = entry.type
        opening?.cancel()
        opening = Transfers.shared.start(share, [entry.name]) { client, progress in
            if let type, AVURLAsset.audiovisualContentTypes.contains(type) {
                let loader = StreamLoader(reader: try await BlockReader(client: client, path: path), type: type)
                try Task.checkCancellation()
                try? AVAudioSession.sharedInstance().setCategory(.playback)
                self.stream = Stream(player: AVPlayer(playerItem: AVPlayerItem(asset: loader.asset)), loader: loader)
                self.stream?.player.play()
            } else {
                let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appending(path: entry.name)
                do { try await client.download(path, to: url, size: entry.size, progress: progress) } catch {
                    try? FileManager.default.removeItem(at: folder)
                    throw error
                }
                self.preview = url
            }
        }
        #endif
    }

    #if os(macOS)
    /// Left open, or opened by a check that ends late, Quick Look would reach for the file on waking, on the main thread, before the share is back.
    func willSleep() {
        checking?.cancel()
        preview = nil
    }
    #endif

    /// A quick change on the server, like a rename: no progress to show, only an error if it fails.
    func change(_ share: Share, then done: @escaping (_ succeeded: Bool) -> Void, _ work: @escaping @Sendable (NFSClient) async throws -> Void) {
        guard !Demo.isOn else { return }
        Task {
            do {
                try await NFSPool.shared.run(share, work)
                done(true)
            } catch {
                AppModel.shared.alert = error.localizedDescription
                done(false)
            }
        }
    }

    func closePreview(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
}

struct FileOpenerPresenter: ViewModifier {
    @Bindable var opener: FileOpener

    func body(content: Content) -> some View {
        content
            .quickLookPreview($opener.preview)
            #if os(macOS)
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in opener.willSleep() }
            #else
            // The Mac previews the file on the share itself; here it's a downloaded copy.
            .onChange(of: opener.preview) { old, new in if new == nil, let old { opener.closePreview(old) } }
            .fullScreenCover(item: $opener.stream) { stream in
                VideoPlayer(player: stream.player).ignoresSafeArea().background(.black)
                    .overlay(alignment: .topLeading) {
                        Button("Done", systemImage: "xmark") { opener.stream = nil }
                            .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large).padding()
                    }
                    .onDisappear { stream.player.pause() }
            }
            #endif
    }
}
