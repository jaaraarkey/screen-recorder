import AVFoundation
import CoreMedia

/// A microphone the user can choose.
struct Microphone: Identifiable, Equatable {
    let id: String
    let name: String

    static func all() -> [Microphone] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        ).devices.map { Microphone(id: $0.uniqueID, name: $0.localizedName) }
    }
}

/// Records one microphone to a lossless file and notes when each part was heard.
/// All mutable state is touched only on `queue`.
final class VoiceRecorder: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Result {
        var first: VoiceTiming.Mark
        var last: VoiceTiming.Mark
        var peak: Float
    }

    private let onLevel: @Sendable (Float) -> Void
    private let onEnded: @Sendable () -> Void
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "be.jaar.ScreenRecorder.voice", qos: .userInitiated)
    private let url: URL

    private var file: AVAudioFile?
    private var first: VoiceTiming.Mark?
    private var last: VoiceTiming.Mark?
    private var written: AVAudioFramePosition = 0
    private var peak: Float = 0
    private var levelPeak: Float = 0
    private var levelFrames = 0
    private var failure: Error?
    private var observers: [NSObjectProtocol] = []

    static let sampleRate = 48_000.0

    init(url: URL, onLevel: @escaping @Sendable (Float) -> Void, onEnded: @escaping @Sendable () -> Void) {
        self.url = url
        self.onLevel = onLevel
        self.onEnded = onEnded
    }

    /// Returns when the first sound has arrived.
    func start(microphone id: String?) async throws {
        let chosen = id.flatMap { AVCaptureDevice(uniqueID: $0) }
        guard let device = chosen ?? AVCaptureDevice.default(for: .audio) else {
            throw RecorderError.noMicrophone
        }
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.sampleRate,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false
        ]
        output.setSampleBufferDelegate(self, queue: queue)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw RecorderError.noMicrophone
        }
        session.addInput(input)
        session.addOutput(output)
        try openFile()

        let center = NotificationCenter.default
        let ended = onEnded
        observers = [
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { _ in ended() },
            center.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil) { _ in ended() }
        ]
        // startRunning blocks, so it stays off the main thread.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                self.session.startRunning()
                done.resume()
            }
        }
        for _ in 0..<100 {
            if queue.sync(execute: { first != nil }) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = try? await stop()
        throw RecorderError.noMicrophone
    }

    func stop() async throws -> Result {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                if self.session.isRunning { self.session.stopRunning() }
                done.resume()
            }
        }
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        return try queue.sync { try finish() }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let clock = session.synchronizationClock,
              let format = sampleBuffer.formatDescription?.audioStreamBasicDescription
        else { return }
        let heard = CMSyncConvertTime(
            sampleBuffer.presentationTimeStamp,
            from: clock,
            to: CMClockGetHostTimeClock()
        ).seconds
        let channels = Int(format.mChannelsPerFrame)
        try? sampleBuffer.withAudioBufferList { list, _ in
            guard let data = list.first?.mData else { return }
            let samples = UnsafeBufferPointer(
                start: data.assumingMemoryBound(to: Float.self),
                count: sampleBuffer.numSamples * channels
            )
            write(Self.mono(samples, channels: channels), heardAt: heard)
        }
    }

    // MARK: - Work on `queue`

    func openFile() throws {
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatAppleLossless,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitDepthHintKey: 24
        ])
    }

    /// `heardAt` is the moment of the first sample on the Mac's clock.
    func write(_ samples: [Float], heardAt: Double) {
        guard file != nil, failure == nil, !samples.isEmpty else { return }
        if let last {
            // Lost sound becomes silence, so everything after it stays in place.
            let position = Double(written) / Self.sampleRate
            let gap = (heardAt - last.host) - (position - last.position)
            if gap > 0.05, gap < 600 { append([Float](repeating: 0, count: Int(gap * Self.sampleRate))) }
        }
        let mark = VoiceTiming.Mark(host: heardAt, position: Double(written) / Self.sampleRate)
        if first == nil { first = mark }
        last = mark
        append(samples)

        let loudest = samples.reduce(0) { max($0, abs($1)) }
        peak = max(peak, loudest)
        levelPeak = max(levelPeak, loudest)
        levelFrames += samples.count
        if levelFrames >= 4_800 {
            onLevel(levelPeak)
            levelPeak = 0
            levelFrames = 0
        }
    }

    private func append(_ samples: [Float]) {
        guard let file, let buffer = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat,
            frameCapacity: AVAudioFrameCount(samples.count)
        ), let channel = buffer.floatChannelData?[0] else { return }
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        do {
            try file.write(from: buffer)
            written += AVAudioFramePosition(samples.count)
        } catch {
            failure = error
            onEnded()
        }
    }

    func finish() throws -> Result {
        file?.close()
        file = nil
        // Even after a write error, what was saved before it is kept.
        guard let first, let last, written > 0 else { throw failure ?? RecorderError.noMicrophone }
        let end = Double(written) / Self.sampleRate
        return Result(
            first: first,
            last: VoiceTiming.Mark(host: last.host + end - last.position, position: end),
            peak: peak
        )
    }

    /// Stereo is averaged. Audio interfaces with many inputs are summed, since usually only one is used.
    static func mono(_ samples: UnsafeBufferPointer<Float>, channels: Int) -> [Float] {
        guard channels > 1 else { return Array(samples) }
        let share: Float = channels == 2 ? 0.5 : 1
        return (0..<samples.count / channels).map { frame in
            var sum: Float = 0
            for channel in 0..<channels { sum += samples[frame * channels + channel] }
            return max(-1, min(1, sum * share))
        }
    }
}
