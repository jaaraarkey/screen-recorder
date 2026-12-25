import AVFoundation
import CoreImage

/// A playable video built from the pieces that were kept, with added sound and pictures over it.
/// Nothing is re-encoded or copied.
struct EditedVideo {
    /// An added track with its file, placed in the edited video.
    struct Sound {
        var track: AudioTrack
        var asset: AVAsset
        /// Seconds of the edited video.
        var start: Double
    }

    /// A picture with its file, placed in the edited video.
    struct Picture {
        var layer: PictureLayer
        var image: CGImage
        /// Seconds of the edited video.
        var start: Double
    }

    let composition: AVComposition
    /// Pixels of the finished picture, after any rotation.
    let size: CGSize
    private let videoTrack: CMPersistentTrackID
    private let transform: CGAffineTransform
    private let videoSound: [CMPersistentTrackID]
    private let added: [UUID: CMPersistentTrackID]

    static func build(
        from asset: AVAsset,
        keeping pieces: [TimeSpan],
        adding sounds: [Sound] = []
    ) async throws -> EditedVideo {
        let composition = AVMutableComposition()
        for piece in pieces {
            let range = CMTimeRange(start: time(piece.start), end: time(piece.end))
            // Picture and sound are inserted together, so they stay in sync.
            try await composition.insertTimeRange(range, of: asset, at: composition.duration)
        }
        guard let source = try await asset.loadTracks(withMediaType: .video).first,
              let picture = composition.tracks(withMediaType: .video).first
        else { throw RecorderError.notAVideo }
        let (transform, naturalSize) = try await source.load(.preferredTransform, .naturalSize)
        for track in composition.tracks(withMediaType: .video) {
            track.preferredTransform = transform
        }
        let turned = CGRect(origin: .zero, size: naturalSize).applying(transform)
        // Some files only turn the picture and leave it outside the frame.
        let upright = transform.concatenating(CGAffineTransform(translationX: -turned.minX, y: -turned.minY))
        // Video encoders need even sizes.
        let size = CGSize(
            width: (turned.width / 2).rounded(.down) * 2,
            height: (turned.height / 2).rounded(.down) * 2
        )
        let videoSound = composition.tracks(withMediaType: .audio).map(\.trackID)
        let total = composition.duration.seconds

        var added: [UUID: CMPersistentTrackID] = [:]
        for sound in sounds {
            let track = sound.track
            // Sound never makes the video longer.
            let played = min(track.playedLength, total - sound.start)
            guard played > 0.01,
                  let source = try await sound.asset.loadTracks(withMediaType: .audio).first,
                  let target = composition.addMutableTrack(
                      withMediaType: .audio,
                      preferredTrackID: kCMPersistentTrackID_Invalid
                  )
            else { continue }
            let range = CMTimeRange(start: time(track.skip), duration: time(played / track.stretch))
            try target.insertTimeRange(range, of: source, at: time(sound.start))
            if track.stretch != 1 {
                target.scaleTimeRange(
                    CMTimeRange(start: time(sound.start), duration: range.duration),
                    toDuration: time(played)
                )
            }
            added[track.id] = target.trackID
        }
        return EditedVideo(
            composition: composition,
            size: size,
            videoTrack: picture.trackID,
            transform: upright.isIdentity ? .identity : Self.flipped(upright, from: naturalSize, to: size),
            videoSound: videoSound,
            added: added
        )
    }

    /// Volumes are kept apart from the composition, so they can change during playback.
    func mix(for edits: Edits) -> AVAudioMix {
        func input(_ id: CMPersistentTrackID, _ volume: Double) -> AVAudioMixInputParameters {
            let input = AVMutableAudioMixInputParameters()
            input.trackID = id
            // Changes only the speed of tracks with clock correction, without artifacts.
            input.audioTimePitchAlgorithm = .varispeed
            input.setVolume(Float(volume), at: .zero)
            return input
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = videoSound.map { input($0, edits.isVideoMuted ? 0 : edits.videoVolume) }
            + edits.tracks.compactMap { track in
                added[track.id].map { input($0, track.isMuted ? 0 : track.volume) }
            }
        return mix
    }

    /// Pictures are kept apart from the composition too. Returns nil when there is nothing to draw,
    /// so such a video is played and exported directly.
    func drawing(_ pictures: [Picture]) -> AVVideoComposition? {
        let total = composition.duration
        let shown = pictures.compactMap { picture -> (range: CMTimeRange, image: CIImage)? in
            let start = CMTimeMaximum(.zero, Self.time(picture.start))
            let end = CMTimeMinimum(total, Self.time(picture.start + picture.layer.length))
            guard start < end else { return nil }
            return (CMTimeRange(start: start, end: end), placed(picture))
        }
        guard !shown.isEmpty else { return nil }

        // A new instruction begins whenever a picture appears or disappears.
        var edges = [.zero, total] + shown.flatMap { [$0.range.start, $0.range.end] }
        edges.sort()
        var instructions: [LayerInstruction] = []
        for (start, end) in zip(edges, edges.dropFirst()) where start < end {
            instructions.append(LayerInstruction(
                timeRange: CMTimeRange(start: start, end: end),
                trackID: videoTrack,
                transform: transform,
                pictures: shown.filter { $0.range.containsTime(start) }.map(\.image)
            ))
        }
        var drawing = AVVideoComposition.Configuration()
        drawing.customVideoCompositorClass = LayerCompositor.self
        drawing.renderSize = size
        // A recording of a still screen has few frames, so pictures need a steady rhythm of their own.
        drawing.frameDuration = CMTime(value: 1, timescale: 30)
        drawing.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        drawing.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        drawing.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        drawing.instructions = instructions
        return AVVideoComposition(configuration: drawing)
    }

    /// Core Image counts from the bottom left corner. Whole pixels keep the edges sharp.
    private func placed(_ picture: Picture) -> CIImage {
        let rect = picture.layer.rect(in: size)
        let (width, height) = (max(1, rect.width.rounded()), max(1, rect.height.rounded()))
        let image = CIImage(cgImage: picture.image, options: [.colorSpace: NSNull()])
        let scale = CGAffineTransform(scaleX: width / image.extent.width, y: height / image.extent.height)
        let move = CGAffineTransform(
            translationX: rect.minX.rounded(),
            y: size.height - rect.minY.rounded() - height
        )
        return image.transformed(by: scale, highQualityDownsample: true).transformed(by: move)
    }

    /// The same rotation for a coordinate system that starts at the bottom left corner.
    private static func flipped(
        _ transform: CGAffineTransform,
        from source: CGSize,
        to result: CGSize
    ) -> CGAffineTransform {
        func flip(_ height: Double) -> CGAffineTransform {
            CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
        }
        return flip(source.height).concatenating(transform).concatenating(flip(result.height))
    }

    static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 48_000)
    }
}
