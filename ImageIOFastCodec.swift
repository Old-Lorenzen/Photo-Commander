import AppKit
import ImageIO
import UniformTypeIdentifiers
enum ImageIOFastCodec {
    static func jpegData(from img: NSImage, quality: CGFloat = 0.92) -> Data? {
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let d = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dst) ? (d as Data) : nil
    }
}
