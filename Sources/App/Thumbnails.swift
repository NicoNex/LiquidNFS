import AVFoundation
import NFSKit
import SwiftUI
import UniformTypeIdentifiers

/// Previews for the file list, read straight from the server.
@MainActor
final class Thumbnails {
    static let shared = Thumbnails()
    nonisolated static let side: CGFloat = 160 // pixels

    // shortcut: in memory only, so they're fetched again at the next launch; keep them on disk if that feels slow
    private let cache = NSCache<NSString, CGImage>()
    /// Files that turned out to have no preview.
    private var none: Set<String> = []
    private var free = 4
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private init() { (cache.countLimit, cache.totalCostLimit) = (600, 64 << 20) }

    private func key(_ share: Share, _ path: String, _ entry: NFSEntry) -> String {
        "\(share.id)\(path)|\(entry.modified.timeIntervalSince1970)|\(entry.size)"
    }

    func cached(_ share: Share, _ path: String, _ entry: NFSEntry) -> CGImage? { cache.object(forKey: key(share, path, entry) as NSString) }

    func load(_ share: Share, _ path: String, _ entry: NFSEntry) async -> CGImage? {
        let key = key(share, path, entry)
        guard !none.contains(key), !entry.isDirectory, entry.size > 0, let type = entry.type else { return nil }
        if Demo.isOn { return Demo.thumbnail(entry, type) }
        guard type.conforms(to: .image) || type.conforms(to: .pdf) || AVURLAsset.audiovisualContentTypes.contains(type) else { return nil }

        // A few at a time, so a folder of photos doesn't crowd out everything else. Rows scrolled past give up their turn.
        if free == 0 { await withCheckedContinuation { waiting.append($0) } } else { free -= 1 }
        defer { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
        guard !Task.isCancelled else { return nil }
        if let image = cache.object(forKey: key as NSString) { return image } // came while waiting
        do {
            let image = try await NFSPool.shared.run(share) { nfs in
                if type.conforms(to: .image) { return try await nfs.imageThumbnail(path, size: entry.size, side: Self.side, upTo: 25_000_000) }
                if type.conforms(to: .pdf) { return try await nfs.pdfThumbnail(path, size: entry.size, side: Self.side, upTo: 25_000_000) }
                return try await Self.media(nfs, path, type)
            }
            if let image { cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height) } else { none.insert(key) }
            return image
        } catch {
            // A file that can't be decoded won't be next time either; a server that didn't answer may.
            if !(error is CancellationError), !(error is NFSError), !Task.isCancelled { none.insert(key) }
            return nil
        }
    }

    /// A frame of a video, or the cover of a song. Only the parts of the file that hold it are read.
    nonisolated private static func media(_ nfs: NFSClient, _ path: String, _ type: UTType) async throws -> CGImage? {
        let loader = StreamLoader(reader: try await BlockReader(client: nfs, path: path), type: type)
        defer { loader.cancel() }
        do { return try await media(loader.asset, type) } catch { throw loader.failure ?? error }
    }

    nonisolated private static func media(_ asset: AVURLAsset, _ type: UTType) async throws -> CGImage? {
        if type.conforms(to: .audio) {
            let metadata = try await asset.load(.commonMetadata)
            guard let cover = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork).first,
                  let data = try await cover.load(.dataValue) else { return nil }
            return NFSClient.thumbnail(data, side)
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: side * 2, height: side * 2)
        // Past the black opening, and whichever complete frame is nearest: anything else would mean reading all that leads to it.
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.positiveInfinity, .positiveInfinity)
        let length = try await asset.load(.duration).seconds
        return try await generator.image(at: CMTime(seconds: length.isFinite ? min(10, length / 10) : 0, preferredTimescale: 600)).image
    }
}
