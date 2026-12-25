import AVFoundation
import os

/// Writes the edited video to an MP4 with the formats YouTube recommends: H.264 and AAC, ready to stream.
final class VideoExporter: @unchecked Sendable {
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let duration: CMTime
    private var steps: [Step] = []
    private let onProgress: @Sendable (Double) -> Void

    static let framesPerSecond = 30.0
    static let audioBitRate = 256_000

    /// Bits per second. Still pictures use much less than this.
    static func videoBitRate(for size: CGSize) -> Int {
        Int(min(max(size.width * size.height * framesPerSecond * 0.1, 5_000_000), 40_000_000))
    }

    /// The largest size the file can reasonably get, used to check for free space.
    static func largestFile(size: CGSize, seconds: Double) -> Int64 {
        Int64(Double(videoBitRate(for: size) + audioBitRate) * seconds / 8 * 1.1)
    }

    init(
        composition: AVComposition,
        mix: AVAudioMix,
        drawing: AVVideoComposition? = nil,
        to url: URL,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let videos = try await composition.loadTracks(withMediaType: .video)
        // The recording comes first, video layers follow.
        guard let video = videos.first else {
            throw RecorderError.notAVideo
        }
        let (naturalSize, transform) = try await video.load(.naturalSize, .preferredTransform)
        let size = drawing?.renderSize ?? naturalSize
        duration = composition.duration
        self.onProgress = onProgress
        reader = try AVAssetReader(asset: composition)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        // Puts the index at the beginning, so YouTube can start processing during the upload.
        writer.shouldOptimizeForNetworkUse = true

        let format = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        let picture: AVAssetReaderOutput
        if let drawing {
            let drawn = AVAssetReaderVideoCompositionOutput(videoTracks: videos, videoSettings: format)
            drawn.videoComposition = drawing
            picture = drawn
        } else {
            picture = AVAssetReaderTrackOutput(track: video, outputSettings: format)
        }
        let encoder = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            // H.264 needs even sizes.
            AVVideoWidthKey: Int(size.width) / 2 * 2,
            AVVideoHeightKey: Int(size.height) / 2 * 2,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Self.videoBitRate(for: size),
                AVVideoExpectedSourceFrameRateKey: Self.framesPerSecond,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ])
        // Drawn frames are already the right way up.
        encoder.transform = drawing == nil ? transform : .identity
        try add(picture, to: encoder)

        let sounds = try await composition.loadTracks(withMediaType: .audio)
        if !sounds.isEmpty {
            let mixed = AVAssetReaderAudioMixOutput(audioTracks: sounds, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false
            ])
            mixed.audioMix = mix
            mixed.audioTimePitchAlgorithm = .varispeed
            try add(mixed, to: AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: Self.audioBitRate
            ]))
        }
    }

    /// Cancelling the task stops the work. The unfinished file is removed by the caller.
    func run() async throws {
        guard writer.startWriting() else { throw problem(writer.error) }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw problem(reader.error)
        }
        writer.startSession(atSourceTime: .zero)

        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                for index in steps.indices {
                    group.addTask { await self.copy(index) }
                }
            }
        } onCancel: {
            stopSteps()
        }

        if Task.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            throw CancellationError()
        }
        guard reader.status == .completed, writer.status == .writing else {
            let error = writer.status == .failed ? writer.error : reader.error
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            throw problem(error)
        }
        // The last picture stays until the sound ends.
        writer.endSession(atSourceTime: duration)
        await writer.finishWriting()
        if Task.isCancelled { throw CancellationError() }
        guard writer.status == .completed else { throw problem(writer.error) }
    }

    private func add(_ output: AVAssetReaderOutput, to input: AVAssetWriterInput) throws {
        output.alwaysCopiesSampleData = false
        input.expectsMediaDataInRealTime = false
        guard reader.canAdd(output), writer.canAdd(input) else { throw problem(nil) }
        reader.add(output)
        writer.add(input)
        steps.append(Step(output: output, input: input))
    }

    private func copy(_ index: Int) async {
        let total = duration.seconds
        var reported = 0.0
        await steps[index].run { sample in
            // Picture is the slow part, so it alone drives the progress bar.
            let progress = sample.presentationTimeStamp.seconds / total
            if index == 0, progress - reported >= 0.002 {
                reported = progress
                self.onProgress(min(progress, 1))
            }
        }
        // A failed writer stops asking for data, so the other track must not wait for it.
        if writer.status == .failed { stopSteps() }
    }

    private func stopSteps() {
        steps.forEach { $0.stop() }
    }

    private func problem(_ error: Error?) -> RecorderError {
        .cannotExport(error?.localizedDescription ?? "unknown error")
    }
}

/// Copies one track. Everything happens on the step's own queue, because AVFoundation
/// crashes when reading is cancelled in the middle of a read.
private final class Step: @unchecked Sendable {
    private let output: AVAssetReaderOutput
    private let input: AVAssetWriterInput
    private let queue = DispatchQueue(label: "be.jaar.ScreenRecorder.export", qos: .userInitiated)
    /// Read before every sample: the loop below can keep the queue busy until the end of the video.
    private let isStopped = OSAllocatedUnfairLock(initialState: false)
    private var isFinished = false
    private var onFinish: (() -> Void)?

    init(output: AVAssetReaderOutput, input: AVAssetWriterInput) {
        self.output = output
        self.input = input
    }

    func run(onSample: @escaping (CMSampleBuffer) -> Void) async {
        nonisolated(unsafe) let onSample = onSample
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                guard !self.isFinished else { return done.resume() }
                self.onFinish = { done.resume() }
                self.input.requestMediaDataWhenReady(on: self.queue) {
                    while !self.isFinished, self.input.isReadyForMoreMediaData {
                        guard !self.isStopped.withLock({ $0 }),
                              let sample = self.output.copyNextSampleBuffer(),
                              self.input.append(sample)
                        else {
                            return self.finish()
                        }
                        onSample(sample)
                    }
                }
            }
        }
    }

    func stop() {
        isStopped.withLock { $0 = true }
        queue.async { self.finish() }
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        input.markAsFinished()
        onFinish?()
        onFinish = nil
    }
}
