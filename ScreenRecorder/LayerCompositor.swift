import AVFoundation
import CoreImage

/// Draws pictures and other videos over the recording. The preview and the export both use it, so they always match.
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
                  let result = request.renderContext.newPixelBuffer()
            else { return request.finish(with: RecorderError.cannotDraw) }
            let area = CGRect(origin: .zero, size: request.renderContext.size)
            var image = CIImage(color: .black).cropped(to: area)
            // A damaged or unusual file can have moments without a picture. They stay black.
            if let frame = request.sourceFrame(byTrackID: part.trackID) {
                image = CIImage(cvPixelBuffer: frame, options: [.colorSpace: NSNull()])
                    .transformed(by: part.transform)
            }
            for layer in part.layers {
                switch layer {
                case .picture(let picture):
                    image = picture.composited(over: image)
                case .video(let track, let place):
                    // At the very edges a video may have no frame yet.
                    guard let frame = request.sourceFrame(byTrackID: track) else { continue }
                    let video = CIImage(cvPixelBuffer: frame, options: [.colorSpace: NSNull()])
                    image = place.apply(to: video).composited(over: image)
                }
            }
            context.render(
                image,
                to: result,
                bounds: area,
                colorSpace: nil
            )
            request.finish(withComposedVideoFrame: result)
        }
    }
}

/// Turns a video frame the right way up and puts it in its place.
struct FramePlace {
    var upright: CGAffineTransform
    var scale: CGAffineTransform
    var move: CGAffineTransform

    func apply(to image: CIImage) -> CIImage {
        image.transformed(by: upright)
            .transformed(by: scale, highQualityDownsample: true)
            .transformed(by: move)
    }
}

/// A piece of the video during which the same layers are shown.
final class LayerInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    enum Layer {
        case picture(CIImage)
        case video(CMPersistentTrackID, FramePlace)
    }

    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = false
    let requiredSourceTrackIDs: [NSValue]?
    /// Frames without layers are handed on untouched.
    let passthroughTrackID: CMPersistentTrackID

    let trackID: CMPersistentTrackID
    let transform: CGAffineTransform
    /// The last one is in front.
    let layers: [Layer]

    init(
        timeRange: CMTimeRange,
        trackID: CMPersistentTrackID,
        transform: CGAffineTransform,
        layers: [Layer]
    ) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.transform = transform
        self.layers = layers
        let videos = layers.compactMap { layer -> CMPersistentTrackID? in
            if case .video(let track, _) = layer { return track }
            return nil
        }
        requiredSourceTrackIDs = ([trackID] + videos).map { NSNumber(value: $0) }
        passthroughTrackID = layers.isEmpty && transform.isIdentity ? trackID : kCMPersistentTrackID_Invalid
    }
}
