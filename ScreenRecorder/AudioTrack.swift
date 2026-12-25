import Foundation

/// Sound added over the video: a voice recording or an existing file.
struct AudioTrack: Codable, Equatable, Identifiable {
    enum Source: Codable, Equatable {
        /// A file in the app's own container.
        case voice(fileName: String)
        /// A file the user picked. The bookmark keeps access between launches.
        case file(bookmark: Data)
    }

    var id = UUID()
    var name: String
    var source: Source
    /// Where the track begins, in seconds of the original recording, so it stays
    /// with the picture when something before it is cut.
    var start: Double
    /// How much of the beginning of the file is left out.
    var skip = 0.0
    /// Seconds of the file that are used after `skip`.
    var length: Double
    /// Seconds of video per second of file. It differs from 1 only by the tiny
    /// clock difference between the microphone and the player.
    var stretch = 1.0
    var volume = 1.0
    var isMuted = false

    var playedLength: Double { length * stretch }

    var isVoice: Bool {
        if case .voice = source { return true }
        return false
    }
}

/// Everything the user can change and undo.
struct Edits: Equatable {
    var cuts = CutList()
    var tracks: [AudioTrack] = []
    /// The last one is in front.
    var layers: [PictureLayer] = []
    /// Volume of the sound recorded together with the video.
    var videoVolume = 1.0
    var isVideoMuted = false
}

/// Works out where a voice recording belongs in the video.
/// The microphone and the player run on different clocks, so both are compared with the Mac's own clock.
struct VoiceTiming {
    /// A position (in the file or in the video) at a moment of the Mac's clock.
    struct Mark {
        var host: Double
        var position: Double
    }

    let start: Double
    let skip: Double
    let length: Double
    let stretch: Double

    /// `playedFrom` is the video position where playback began.
    init?(playedFrom: Double, player: (first: Mark, last: Mark), file: (first: Mark, last: Mark)) {
        let playerRate = Self.rate(player.first, player.last)
        let fileRate = Self.rate(file.first, file.last)
        let hostAtStart = player.first.host + (playedFrom - player.first.position) / playerRate
        let fileAtStart = file.first.position + (hostAtStart - file.first.host) * fileRate
        let fileAtEnd = min(
            file.last.position,
            file.last.position + (player.last.host - file.last.host) * fileRate
        )
        // A microphone that woke up late starts a little into the video instead.
        let skip = max(0, fileAtStart)
        let length = fileAtEnd - skip
        guard length > 0 else { return nil }

        let ratio = playerRate / fileRate
        // Correct only what can be heard, and ignore values no real clock would give.
        let isUseful = abs(ratio - 1) * length > 0.002 && abs(ratio - 1) < 0.002
        self.stretch = isUseful ? ratio : 1
        self.skip = skip
        self.length = length
        self.start = playedFrom + max(0, -fileAtStart) * stretch
    }

    private static func rate(_ first: Mark, _ last: Mark) -> Double {
        // Too short to measure: a few milliseconds of jitter would look like drift.
        guard last.host - first.host > 20 else { return 1 }
        return (last.position - first.position) / (last.host - first.host)
    }
}
