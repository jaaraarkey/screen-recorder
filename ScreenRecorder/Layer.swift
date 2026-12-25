import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// A picture or a second video shown over the recording for some time. The file itself is never changed.
struct Layer: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    /// Keeps access to the file between launches.
    var bookmark: Data
    /// Where the layer appears, in seconds of the original recording, like an audio track.
    var start: Double
    /// Seconds of the edited video.
    var length: Double
    /// Middle of the layer as a share of the video size, counted from the top left corner.
    var centerX = 0.5
    var centerY = 0.5
    /// Width as a share of the video width.
    var width: Double
    /// Width divided by height. Resizing keeps it.
    var aspect: Double
    /// Only for video files.
    var clip: Clip?

    struct Clip: Codable, Equatable {
        /// Seconds left out at the beginning of the file.
        var skip = 0.0
        /// Seconds of the whole file.
        var fileLength: Double
        var hasSound: Bool
        var volume = 1.0
        var isMuted = false
    }

    static let shortest = 0.1
    static let widths = 0.02...4.0

    /// Pixels of the video, counted from the top left corner.
    func rect(in size: CGSize) -> CGRect {
        let pixelWidth = width * size.width
        let pixelHeight = pixelWidth / aspect
        return CGRect(
            x: centerX * size.width - pixelWidth / 2,
            y: centerY * size.height - pixelHeight / 2,
            width: pixelWidth,
            height: pixelHeight
        )
    }

    /// A video cannot last longer than its file.
    mutating func trim(length newLength: Double) {
        let longest = clip.map { $0.fileLength - $0.skip } ?? .infinity
        length = max(Self.shortest, min(newLength, longest))
    }

    /// Leaves out the beginning of a video. The rest keeps its end in the file.
    mutating func trim(skip newSkip: Double) {
        guard let old = clip else { return }
        let skip = min(max(0, newSkip), old.skip + length - Self.shortest)
        clip?.skip = skip
        trim(length: length + old.skip - skip)
    }

    /// The middle always stays inside the video, so a picture cannot get lost.
    mutating func place(center: CGPoint, width newWidth: Double) {
        centerX = min(max(0, center.x), 1)
        centerY = min(max(0, center.y), 1)
        width = min(max(Self.widths.lowerBound, newWidth), Self.widths.upperBound)
    }

    /// Real size, unless that would cover too much of the video.
    static func startingWidth(of picture: CGSize, in video: CGSize) -> Double {
        let scale = min(1, 0.4 * video.width / picture.width, 0.4 * video.height / picture.height)
        return max(widths.lowerBound, picture.width * scale / video.width)
    }
}

enum PictureFile {
    /// Larger pictures are reduced, because no video here is that big.
    private static let maxSide = 4096

    /// Reads the picture the right way up, also when a camera saved it rotated.
    static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { return nil }
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), maxSide)
        ] as CFDictionary)
        return image.flatMap(inVideoColors)
    }

    /// The colors macOS uses for Rec. 709 video, so the picture looks the same as in other apps.
    private static func inVideoColors(_ image: CGImage) -> CGImage? {
        let tags = [
            kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
            kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ] as CFDictionary
        guard let space = CVImageBufferCreateColorSpaceFromAttachments(tags)?.takeRetainedValue(),
              let canvas = CGContext(
                  data: nil,
                  width: image.width,
                  height: image.height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return canvas.makeImage()
    }
}
