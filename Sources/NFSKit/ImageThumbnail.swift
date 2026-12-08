import CoreGraphics
import Foundation
import ImageIO

extension NFSClient {
    /// Cameras put a small preview at the start of a photo: usually that is all that has to cross the network.
    public func imageThumbnail(_ path: String, size: Int64, side: CGFloat, upTo limit: Int64 = 6_000_000) async throws -> CGImage? {
        try await with(path, flags: O_RDONLY) { file in
            let start = try await read(file, at: 0, count: 128 * 1024)
            if let embedded = Self.thumbnail(start, side, embedded: true) { return embedded }
            // shortcut: the whole photo in memory, so big ones get no preview; stream them if that's ever missed
            guard size < limit else { return nil }
            return Self.thumbnail(try await rest(of: file, size, after: start), side)
        }
    }

    public func pdfThumbnail(_ path: String, size: Int64, side: CGFloat, upTo limit: Int64) async throws -> CGImage? {
        guard size < limit, let provider = CGDataProvider(data: try await with(path, flags: O_RDONLY, { try await rest(of: $0, size) }) as CFData),
              let page = CGPDFDocument(provider)?.page(at: 1) else { return nil }
        var box = CGRect(origin: .zero, size: page.getBoxRect(.cropBox).size)
        if page.rotationAngle % 180 != 0 { box.size = CGSize(width: box.height, height: box.width) }
        let scale = side / max(box.width, box.height, 1)
        guard let context = CGContext(data: nil, width: max(1, Int(box.width * scale)), height: max(1, Int(box.height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: box, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    /// In pieces, so it stops when the row it's for is scrolled away.
    private func rest(of file: File, _ size: Int64, after start: Data = Data()) async throws -> Data {
        var data = start
        while data.count < size {
            try Task.checkCancellation()
            let next = try await read(file, at: Int64(data.count), count: min(1 << 20, Int(size) - data.count))
            if next.isEmpty { break }
            data += next
        }
        return data
    }

    /// `embedded` is only the preview a photo carries inside; otherwise one is made from the whole picture.
    public static func thumbnail(_ data: Data, _ side: CGFloat, embedded: Bool = false) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceCreateThumbnailFromImageAlways: !embedded,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false] // unless told, it makes a preview out of half a photo
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
