import AVFoundation
import CoreImage

/// A playable video built from the pieces that were kept, with added sound and layers over it.
/// Nothing is re-encoded or copied.
struct EditedVideo {
    /// An added track with its file, placed in the edited video.
    struct Sound {
        var track: AudioTrack
        var asset: AVAsset
        /// Seconds of the edited video.
        var start: Double
    }

    /// A layer with its file, placed in the edited video.
    struct Overlay {
        enum Content {
            case picture(CGImage)
            case video(AVAsset)
        }

        var layer: Layer
        var content: Content
        /// Seconds of the edited video.
        var start: Double
    }

    /// A video layer inside the composition.
    private struct Clip {
        var track: CMPersistentTrackID
        var range: CMTimeRange
        var upright: CGAffineTransform
        var size: CGSize
    }

    let composition: AVComposition
    /// Pixels of the finished picture, after any rotation.
    let size: CGSize
    private let videoTrack: CMPersistentTrackID
    private let transform: CGAffineTransform
    private let videoSound: [CMPersistentTrackID]
    private let added: [UUID: CMPersistentTrackID]
    private let clips: [UUID: Clip]

    static func build(
        from asset: AVAsset,
        keeping pieces: [TimeSpan],
        adding sounds: [Sound] = [],
        overlays: [Overlay] = []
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
        let (transform, naturalSize, seen) = try await source.load(.preferredTransform, .naturalSize, .timeRange)
        try holdLastFrame(of: source, seenUntil: seen.end, in: picture)
        for track in composition.tracks(withMediaType: .video) {
            track.preferredTransform = transform
        }
        let (upright, turnedSize) = Self.upright(transform, naturalSize)
        // Video encoders need even sizes.
        let size = CGSize(
            width: (turnedSize.width / 2).rounded(.down) * 2,
            height: (turnedSize.height / 2).rounded(.down) * 2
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
        var clips: [UUID: Clip] = [:]
        for overlay in overlays {
            guard case .video(let asset) = overlay.content else { continue }
            guard let (clip, sound) = try await add(overlay, asset, to: composition, total: total) else { continue }
            clips[overlay.layer.id] = clip
            added[overlay.layer.id] = sound
        }
        return EditedVideo(
            composition: composition,
            size: size,
            videoTrack: picture.trackID,
            transform: upright.isIdentity ? .identity : Self.flipped(upright, from: naturalSize, to: size),
            videoSound: videoSound,
            added: added,
            clips: clips
        )
    }

    /// In some files the picture ends before the sound. Layers need a frame below them until the end,
    /// so the last frame fills the rest.
    private static func holdLastFrame(
        of source: AVAssetTrack,
        seenUntil end: CMTime,
        in track: AVMutableCompositionTrack
    ) throws {
        let last = CMTimeRange(start: end - CMTime(value: 1, timescale: 100), end: end)
        for piece in track.segments.map(\.timeMapping).reversed() {
            let missing = CMTimeMinimum(piece.source.end - end, piece.source.duration)
            // Less than one frame is not visible.
            guard missing.seconds > 1.0 / 60 else { continue }
            let gap = CMTimeRange(start: piece.target.end - missing, duration: missing)
            track.removeTimeRange(gap)
            try track.insertTimeRange(last, of: source, at: gap.start)
            track.scaleTimeRange(CMTimeRange(start: gap.start, duration: last.duration), toDuration: missing)
        }
    }

    /// Adds the picture and sound of a video layer. Returns nil when none of it would be seen.
    private static func add(
        _ overlay: Overlay,
        _ asset: AVAsset,
        to composition: AVMutableComposition,
        total: Double
    ) async throws -> (Clip, CMPersistentTrackID?)? {
        let layer = overlay.layer
        let length = min(layer.length, total - overlay.start)
        guard length > 0.01, let source = try await asset.loadTracks(withMediaType: .video).first,
              let target = composition.addMutableTrack(
                  withMediaType: .video,
                  preferredTrackID: kCMPersistentTrackID_Invalid
              )
        else { return nil }
        let start = time(overlay.start)
        let wanted = CMTimeRange(start: time(layer.clip?.skip ?? 0), duration: time(length))

        /// Tracks of one file can begin and end at slightly different times.
        func insert(_ track: AVAssetTrack, into target: AVMutableCompositionTrack) async throws -> CMTimeRange? {
            let range = try await track.load(.timeRange).intersection(wanted)
            guard range.duration > .zero else { return nil }
            let place = start + (range.start - wanted.start)
            try target.insertTimeRange(range, of: track, at: place)
            return CMTimeRange(start: place, duration: range.duration)
        }

        guard let range = try await insert(source, into: target) else {
            composition.removeTrack(target)
            return nil
        }
        let (transform, naturalSize) = try await source.load(.preferredTransform, .naturalSize)
        let (upright, size) = Self.upright(transform, naturalSize)
        let clip = Clip(
            track: target.trackID,
            range: range,
            upright: flipped(upright, from: naturalSize, to: size),
            size: size
        )
        guard let sound = try await asset.loadTracks(withMediaType: .audio).first,
              let soundTarget = composition.addMutableTrack(
                  withMediaType: .audio,
                  preferredTrackID: kCMPersistentTrackID_Invalid
              )
        else { return (clip, nil) }
        guard try await insert(sound, into: soundTarget) != nil else {
            composition.removeTrack(soundTarget)
            return (clip, nil)
        }
        return (clip, soundTarget.trackID)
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
            + edits.layers.compactMap { layer in
                guard let clip = layer.clip else { return nil }
                return added[layer.id].map { input($0, clip.isMuted ? 0 : clip.volume) }
            }
        return mix
    }

    /// Places and sizes are kept apart from the composition too. Returns nil when there is nothing to draw,
    /// so such a video is played and exported directly.
    func drawing(_ overlays: [Overlay]) -> AVVideoComposition? {
        let total = composition.duration
        let shown = overlays.compactMap { overlay -> (range: CMTimeRange, layer: LayerInstruction.Layer)? in
            switch overlay.content {
            case .picture(let image):
                let start = CMTimeMaximum(.zero, Self.time(overlay.start))
                let end = CMTimeMinimum(total, Self.time(overlay.start + overlay.layer.length))
                guard start < end else { return nil }
                let picture = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
                let place = place(overlay.layer, contentSize: picture.extent.size, upright: .identity)
                return (CMTimeRange(start: start, end: end), .picture(place.apply(to: picture)))
            case .video:
                // The composition decides when a video plays, also while its bar is being dragged.
                guard let clip = clips[overlay.layer.id] else { return nil }
                let place = place(overlay.layer, contentSize: clip.size, upright: clip.upright)
                return (clip.range, .video(clip.track, place))
            }
        }
        guard !shown.isEmpty else { return nil }

        // A new instruction begins whenever a layer appears or disappears.
        var edges = [.zero, total] + shown.flatMap { [$0.range.start, $0.range.end] }
        edges.sort()
        var instructions: [LayerInstruction] = []
        for (start, end) in zip(edges, edges.dropFirst()) where start < end {
            instructions.append(LayerInstruction(
                timeRange: CMTimeRange(start: start, end: end),
                trackID: videoTrack,
                transform: transform,
                layers: shown.filter { $0.range.containsTime(start) }.map(\.layer)
            ))
        }
        var drawing = AVVideoComposition.Configuration()
        drawing.customVideoCompositorClass = LayerCompositor.self
        drawing.renderSize = size
        // A recording of a still screen has few frames, so layers need a steady rhythm of their own.
        drawing.frameDuration = CMTime(value: 1, timescale: 30)
        drawing.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        drawing.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        drawing.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        drawing.instructions = instructions
        return AVVideoComposition(configuration: drawing)
    }

    /// Core Image counts from the bottom left corner. Whole pixels keep the edges sharp.
    private func place(_ layer: Layer, contentSize: CGSize, upright: CGAffineTransform) -> FramePlace {
        let rect = layer.rect(in: size)
        let (width, height) = (max(1, rect.width.rounded()), max(1, rect.height.rounded()))
        return FramePlace(
            upright: upright,
            scale: CGAffineTransform(scaleX: width / contentSize.width, y: height / contentSize.height),
            move: CGAffineTransform(
                translationX: rect.minX.rounded(),
                y: size.height - rect.minY.rounded() - height
            )
        )
    }

    /// Some files only turn the picture and leave it outside the frame, so it is moved back.
    static func upright(_ transform: CGAffineTransform, _ size: CGSize) -> (CGAffineTransform, CGSize) {
        let turned = CGRect(origin: .zero, size: size).applying(transform)
        return (
            transform.concatenating(CGAffineTransform(translationX: -turned.minX, y: -turned.minY)),
            turned.size
        )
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
        // Rounded, because CMTime cuts the rest off, and one step too early shows the previous frame.
        CMTime(value: Int64((seconds * 48_000).rounded()), timescale: 48_000)
    }
}
