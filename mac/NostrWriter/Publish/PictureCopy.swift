import AppKit
import ImageIO
import UniformTypeIdentifiers
import WriterNostr

/// The copy of a picture that readers get. It says nothing about where, when
/// or with which camera it was taken.
enum PictureCopy {
    struct Ready: Sendable { let data: Data, type: String, width: Int, height: Int }
    static let longest = 2_560

    static func make(_ picture: Data) -> Ready? {
        guard let source = CGImageSourceCreateWithData(picture as CFData, nil), CGImageSourceGetCount(source) > 0,
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        let isUpright = (facts[kCGImagePropertyOrientation] as? Int ?? 1) == 1, isSmall = max(width, height) <= longest
        let type = CGImageSourceGetType(source).map { $0 as String }, isPNG = type == UTType.png.identifier
        let moves = CGImageSourceGetCount(source) > 1
        if isUpright, isSmall || moves, let clean = PictureStrip.clean(picture) { return Ready(data: clean.data, type: clean.type, width: width, height: height) }
        // Written anew from its pixels, upright.
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: min(longest, max(width, height)), kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(out, (isPNG ? UTType.png : .jpeg).identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, isPNG ? nil : [kCGImageDestinationLossyCompressionQuality: isSmall ? 0.9 : 0.85] as CFDictionary)
        // ImageIO writes a small note of its own; that goes as well.
        guard CGImageDestinationFinalize(target), let clean = PictureStrip.clean(out as Data) else { return nil }
        return Ready(data: clean.data, type: clean.type, width: image.width, height: image.height)
    }
}
