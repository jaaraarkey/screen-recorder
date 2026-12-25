import AVFoundation

/// Builds a playable video from the pieces that were kept. Nothing is re-encoded or copied.
enum EditedVideo {
    static func build(from asset: AVAsset, keeping pieces: [TimeSpan]) async throws -> AVComposition {
        let composition = AVMutableComposition()
        for piece in pieces {
            let range = CMTimeRange(start: time(piece.start), end: time(piece.end))
            // Picture and sound are inserted together, so they stay in sync.
            try await composition.insertTimeRange(range, of: asset, at: composition.duration)
        }
        if let source = try await asset.loadTracks(withMediaType: .video).first {
            let transform = try await source.load(.preferredTransform)
            for track in composition.tracks(withMediaType: .video) {
                track.preferredTransform = transform
            }
        }
        return composition
    }

    static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 48_000)
    }
}
