import AVFoundation
import CoreImage

/// Draws pictures over the video. The preview and the export both use it, so they always match.
final class LayerCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private static let format = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        kCVPixelBufferMetalCompatibilityKey as String: true
    ] as [String: any Sendable]

    // No color matching here: it would make the recording brighter while a picture is shown.
    // Pictures get the colors of the video when they are loaded.
    private let context = CIContext(options: [
        .workingColorSpace: NSNull(),
        .cacheIntermediates: false
    ])

    var sourcePixelBufferAttributes: [String: any Sendable]? { Self.format }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { Self.format }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            guard let part = request.videoCompositionInstruction as? LayerInstruction,
                  let frame = request.sourceFrame(byTrackID: part.trackID),
                  let result = request.renderContext.newPixelBuffer()
            else { return request.finish(with: RecorderError.cannotDraw) }
            var image = CIImage(cvPixelBuffer: frame, options: [.colorSpace: NSNull()]).transformed(by: part.transform)
            for picture in part.pictures { image = picture.composited(over: image) }
            context.render(
                image,
                to: result,
                bounds: CGRect(origin: .zero, size: request.renderContext.size),
                colorSpace: nil
            )
            request.finish(withComposedVideoFrame: result)
        }
    }
}

/// A piece of the video during which the same pictures are shown.
final class LayerInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = false
    let requiredSourceTrackIDs: [NSValue]?
    /// Frames without pictures are handed on untouched.
    let passthroughTrackID: CMPersistentTrackID

    let trackID: CMPersistentTrackID
    let transform: CGAffineTransform
    let pictures: [CIImage]

    init(
        timeRange: CMTimeRange,
        trackID: CMPersistentTrackID,
        transform: CGAffineTransform,
        pictures: [CIImage]
    ) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.transform = transform
        self.pictures = pictures
        requiredSourceTrackIDs = [NSNumber(value: trackID)]
        passthroughTrackID = pictures.isEmpty && transform.isIdentity ? trackID : kCMPersistentTrackID_Invalid
    }
}
