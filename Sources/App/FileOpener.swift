import AVKit
import NFSKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// Opens, copies and changes files from the list. On iOS video and sound stream straight from the server and the rest is
/// downloaded to be previewed; on the Mac the share is mounted, so the preview reads the file where it is.
@MainActor @Observable
final class FileOpener {
    struct Stream: Identifiable { let id = UUID(); let player: AVPlayer; let loader: StreamLoader }

    var preview: URL?
    var stream: Stream?
    var failure: String?
    private(set) var progress: Progress?
    private(set) var working: LocalizedStringKey = "Opening…"
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Whether the job running may give way to a newer one.
    @ObservationIgnored private var replaceable = false

    func open(_ share: Share, _ path: String, _ entry: NFSEntry) {
        guard !Demo.isOn else { return }
        #if os(macOS)
        preview = Mounter.mountPoint(share).appending(path: path)
        #else
        let type = entry.type
        run("Opening…", share, size: entry.size, replaceable: true) { client, progress in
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

    /// Copies files and folders from the share into a folder the user picked on this device.
    func copy(_ share: Share, _ paths: [String], to folder: URL) {
        run("Copying…", share, size: Int64(paths.count)) { client, progress in
            let allowed = folder.startAccessingSecurityScopedResource()
            defer { if allowed { folder.stopAccessingSecurityScopedResource() } }
            for path in paths {
                let part = Progress(totalUnitCount: 1, parent: progress, pendingUnitCount: 1)
                try await client.copy(path, into: folder, progress: part)
            }
        }
    }

    /// Copies files and folders the user picked on this device into `folder` on the share.
    func upload(_ share: Share, _ urls: [URL], into folder: String, then done: @escaping () -> Void) {
        run("Uploading…", share, size: Int64(urls.count), then: done) { client, progress in
            for url in urls {
                let allowed = url.startAccessingSecurityScopedResource()
                defer { if allowed { url.stopAccessingSecurityScopedResource() } }
                let part = Progress(totalUnitCount: 1, parent: progress, pendingUnitCount: 1)
                try await client.copy(url, into: folder, progress: part)
            }
        }
    }

    /// A quick change on the server, like a rename: no progress to show, only an error if it fails.
    func change(_ share: Share, then done: @escaping (_ succeeded: Bool) -> Void, _ work: @escaping @Sendable (NFSClient) async throws -> Void) {
        guard !Demo.isOn else { return }
        Task {
            do {
                try await NFSPool.shared.run(share, work)
                done(true)
            } catch {
                failure = error.localizedDescription
                done(false)
            }
        }
    }

    private func run(_ title: LocalizedStringKey, _ share: Share, size: Int64, replaceable: Bool = false, then done: @escaping () -> Void = {},
                     _ work: @escaping (NFSClient, Progress) async throws -> Void) {
        guard !Demo.isOn else { return }
        // A newer preview replaces the one loading, but a copy is never dropped for another job.
        guard progress == nil || self.replaceable else { return failure = String(localized: "Wait for the copy in progress to finish.") }
        cancel()
        self.replaceable = replaceable
        let progress = Progress(totalUnitCount: max(size, 1))
        (self.progress, working) = (progress, title)
        task = Task {
            defer { if !Task.isCancelled { self.progress = nil } }
            do { try await work(try await NFSPool.shared.client(for: share), progress) } catch is CancellationError {
            } catch { failure = error.localizedDescription }
            done()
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
            #if os(iOS)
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
            .alert(opener.failure ?? "", isPresented: Binding { opener.failure != nil } set: { if !$0 { opener.failure = nil } }) { Button("OK") {} }
            .safeAreaInset(edge: .bottom) {
                if let progress = opener.progress {
                    HStack(spacing: 14) {
                        ProgressView(progress).progressViewStyle(.circular).labelsHidden()
                        Text(opener.working).fontWeight(.semibold)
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
