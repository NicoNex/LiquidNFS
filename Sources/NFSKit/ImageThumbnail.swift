import CoreGraphics
import Foundation
import ImageIO

extension NFSClient {
    /// Cameras put a small preview at the start of a photo: usually that is all that has to cross the network.
    public func imageThumbnail(_ path: String, size: Int64, side: CGFloat, upTo limit: Int64 = 6_000_000) async throws -> CGImage? {
        if let embedded = decode(try await head(path, 128 * 1024), side, embedded: true) { return embedded }
        // shortcut: the whole photo in memory, so big ones get no preview; stream them if that's ever missed
        guard size < limit else { return nil }
        return decode(try await head(path, Int(size)), side, embedded: false)
    }

    public func pdfThumbnail(_ path: String, size: Int64, side: CGFloat, upTo limit: Int64 = 6_000_000) async throws -> CGImage? {
        guard size < limit, let provider = CGDataProvider(data: try await head(path, Int(size)) as CFData),
              let page = CGPDFDocument(provider)?.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let scale = side / max(box.width, box.height, 1)
        guard let context = CGContext(data: nil, width: max(1, Int(box.width * scale)), height: max(1, Int(box.height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        return context.makeImage()
    }

    private func head(_ path: String, _ count: Int) async throws -> Data {
        try await with(path, flags: O_RDONLY) { try await read($0, at: 0, count: count) }
    }

    private func decode(_ data: Data, _ side: CGFloat, embedded: Bool) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceCreateThumbnailFromImageAlways: !embedded,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false] // unless told, it makes a preview out of half a photo
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
