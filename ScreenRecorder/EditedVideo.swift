import AVFoundation

/// A playable video built from the pieces that were kept, with the added sound over it.
/// Nothing is re-encoded or copied.
struct EditedVideo {
    /// An added track with its file, placed in the edited video.
    struct Sound {
        var track: AudioTrack
        var asset: AVAsset
        /// Seconds of the edited video.
        var start: Double
    }

    let composition: AVComposition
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
        if let source = try await asset.loadTracks(withMediaType: .video).first {
            let transform = try await source.load(.preferredTransform)
            for track in composition.tracks(withMediaType: .video) {
                track.preferredTransform = transform
            }
        }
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
        return EditedVideo(composition: composition, videoSound: videoSound, added: added)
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

    static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 48_000)
    }
}
