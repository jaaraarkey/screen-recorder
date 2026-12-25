import AVFoundation
import CoreMedia
import ScreenCaptureKit

/// Captures one source with computer audio and streams it straight to disk.
/// All mutable state is touched only on `queue`.
final class CaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Called once if capture ends by itself. The text is nil when the user stopped it from the menu bar.
    private let onEnded: @Sendable (String?) -> Void

    private let queue = DispatchQueue(label: "be.jaar.ScreenRecorder.capture", qos: .userInitiated)
    private let filter: SCContentFilter
    private let configuration = SCStreamConfiguration()
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput

    private var stream: SCStream?
    private var heartbeat: DispatchSourceTimer?
    private var sessionStarted = false
    private var closed = false
    private var endReported = false
    private var lastFrame: CMSampleBuffer?
    private var lastVideoTime = CMTime.zero

    private static let framesPerSecond = 30
    private static let maxSide: CGFloat = 3840
    private static let userStoppedCode = -3817

    init(filter: SCContentFilter, url: URL, onEnded: @escaping @Sendable (String?) -> Void) throws {
        self.filter = filter
        self.onEnded = onEnded

        let scale = CGFloat(filter.pointPixelScale)
        let pixelWidth = filter.contentRect.width * scale
        let pixelHeight = filter.contentRect.height * scale
        let shrink = min(1, CaptureEngine.maxSide / max(pixelWidth, pixelHeight, 1))
        let width = CaptureEngine.evenSize(pixelWidth * shrink)
        let height = CaptureEngine.evenSize(pixelHeight * shrink)

        configuration.width = width
        configuration.height = height
        configuration.scalesToFit = true
        configuration.showsCursor = true
        configuration.queueDepth = 8
        configuration.colorSpaceName = CGColorSpace.itur_709
        configuration.minimumFrameInterval = CMTime(
            value: 1,
            timescale: CMTimeScale(CaptureEngine.framesPerSecond)
        )
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2

        let bitRate = Double(width * height * CaptureEngine.framesPerSecond) * 0.06
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: Int(min(max(bitRate, 4_000_000), 20_000_000)),
            AVVideoExpectedSourceFrameRateKey: CaptureEngine.framesPerSecond,
            AVVideoMaxKeyFrameIntervalDurationKey: 2
        ]
        let color: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
        ]
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: color,
            AVVideoCompressionPropertiesKey: compression
        ])
        audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 192_000
        ])
        videoInput.expectsMediaDataInRealTime = true
        audioInput.expectsMediaDataInRealTime = true

        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // The file stays playable after a crash, except for the last few seconds.
        writer.movieFragmentInterval = CMTime(value: 5, timescale: 1)
        writer.add(videoInput)
        writer.add(audioInput)
        super.init()
    }

    func start() async throws {
        guard writer.startWriting() else {
            throw RecorderError.cannotWrite(writer.error?.localizedDescription ?? "unknown error")
        }
        do {
            let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            self.stream = stream
            try await stream.startCapture()
        } catch {
            await discard()
            throw error
        }
        queue.async { self.startHeartbeat() }
    }

    /// Stops capture and closes the file. Safe to call after the stream ended by itself.
    func stop() async throws {
        try? await stream?.stopCapture()
        let hasPicture = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            queue.async { done.resume(returning: self.closeSession()) }
        }
        guard hasPicture else {
            writer.cancelWriting()
            throw RecorderError.nothingRecorded
        }
        if writer.status == .writing {
            await writer.finishWriting()
        }
        if writer.status != .completed {
            throw RecorderError.cannotWrite(writer.error?.localizedDescription ?? "unknown error")
        }
    }

    // MARK: - Capture callbacks

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard !closed, sampleBuffer.isValid else { return }
        guard writer.status == .writing else {
            reportEnd(writer.error?.localizedDescription ?? "The file could not be written.")
            return
        }
        switch type {
        case .screen:
            if Self.isCompleteFrame(sampleBuffer) { appendVideo(sampleBuffer) }
        case .audio:
            // Audio before the first picture is skipped so both tracks start together.
            guard sessionStarted, audioInput.isReadyForMoreMediaData else { return }
            audioInput.append(sampleBuffer)
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let stoppedByUser = (error as NSError).code == Self.userStoppedCode
        let text = stoppedByUser ? nil : error.localizedDescription
        queue.async { self.reportEnd(text) }
    }

    // MARK: - Work on `queue`

    private func appendVideo(_ frame: CMSampleBuffer) {
        let time = frame.presentationTimeStamp
        if !sessionStarted {
            writer.startSession(atSourceTime: time)
            sessionStarted = true
        } else if time <= lastVideoTime {
            return
        }
        lastFrame = frame
        guard videoInput.isReadyForMoreMediaData else { return }
        if videoInput.append(frame) { lastVideoTime = time }
    }

    /// macOS sends no frames while the picture is still, so the last one is repeated.
    private func startHeartbeat() {
        guard !closed else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 0.5)
        timer.setEventHandler { [weak self] in
            guard let self, !self.closed, self.writer.status == .writing else { return }
            let delay = CMTime(value: 1, timescale: 4)
            let time = CMTimeSubtract(Self.now(), delay)
            let gap = CMTimeSubtract(time, self.lastVideoTime)
            if gap.seconds >= 0.5 { self.repeatLastFrame(at: time) }
        }
        timer.resume()
        heartbeat = timer
    }

    private func repeatLastFrame(at time: CMTime) {
        guard let lastFrame else { return }
        let timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: time,
            decodeTimeStamp: .invalid
        )
        if let copy = try? CMSampleBuffer(copying: lastFrame, withNewTiming: [timing]) {
            appendVideo(copy)
        }
    }

    /// Returns false if no picture ever arrived.
    private func closeSession() -> Bool {
        heartbeat?.cancel()
        heartbeat = nil
        guard !closed else { return sessionStarted }
        if sessionStarted, writer.status == .writing {
            let end = Self.now()
            repeatLastFrame(at: end)
            writer.endSession(atSourceTime: end)
        }
        closed = true
        lastFrame = nil
        return sessionStarted
    }

    private func reportEnd(_ text: String?) {
        guard !closed, !endReported else { return }
        endReported = true
        onEnded(text)
    }

    private func discard() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                self.closed = true
                self.lastFrame = nil
                done.resume()
            }
        }
        writer.cancelWriting()
    }

    // MARK: - Helpers

    private static func now() -> CMTime {
        CMClockGetTime(CMClockGetHostTimeClock())
    }

    private static func evenSize(_ value: CGFloat) -> Int {
        max(2, Int(value) / 2 * 2)
    }

    private static func isCompleteFrame(_ buffer: CMSampleBuffer) -> Bool {
        guard buffer.imageBuffer != nil,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(
                  buffer,
                  createIfNecessary: false
              ) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int
        else { return false }
        return SCFrameStatus(rawValue: rawStatus) == .complete
    }
}
