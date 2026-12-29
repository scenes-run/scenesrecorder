import AVFoundation

/// Writes one take: the video, the system sound, and the microphone as a
/// second audio track. All samples carry the host clock, so the tracks stay
/// in sync. The system sound is always the first audio track: players and
/// Studio use that one, and the microphone track is off by default.
///
/// All state belongs to `queue`, the queue of the stream samples.
final class TakeWriter: @unchecked Sendable {
    private let queue: DispatchQueue
    private let writer: AVAssetWriter
    private let frameRate: Int
    private let video: AVAssetWriterInput
    private let pixels: AVAssetWriterInputPixelBufferAdaptor
    private let system: AudioTrack
    private let microphone: AudioTrack?

    private var startTime: CMTime?
    private var stopTime: CMTime?
    private var lastFrame: (buffer: CVPixelBuffer, time: CMTime)?
    private var startWaiter: CheckedContinuation<Void, Error>?
    private var finishWaiter: CheckedContinuation<Bool, Error>?
    private var ended = false

    /// The take failed while it recorded.
    var onFailure: (@Sendable (Error) -> Void)?

    private final class AudioTrack {
        let input: AVAssetWriterInput
        var waiting: [CMSampleBuffer] = []
        var end = CMTime.negativeInfinity
        var hasSamples = false

        init(channels: Int, bitRate: Int) {
            input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: bitRate,
            ])
            input.expectsMediaDataInRealTime = true
        }

        /// Append the samples in order; returns false when the writer failed.
        func drain() -> Bool {
            while !waiting.isEmpty, input.isReadyForMoreMediaData {
                guard input.append(waiting.removeFirst()) else { return false }
                hasSamples = true
            }
            return true
        }
    }

    init(url: URL, size: CGSize, codec: VideoCodec, frameRate: Int, microphone: Bool, queue: DispatchQueue) throws {
        self.queue = queue
        self.frameRate = frameRate
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        // The part before a crash or a power loss stays playable.
        writer.movieFragmentInterval = CMTime(value: 2, timescale: 1)
        let bitsPerPixel = codec == .hevc ? 0.05 : 0.08
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : .h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(size.width * size.height * Double(frameRate) * bitsPerPixel),
                AVVideoExpectedSourceFrameRateKey: frameRate,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
                // Movie fragments fail at random with reordered frames (error -16341).
                AVVideoAllowFrameReorderingKey: false,
            ],
        ])
        video.expectsMediaDataInRealTime = true
        pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        system = AudioTrack(channels: 2, bitRate: 192_000)
        self.microphone = microphone ? AudioTrack(channels: 1, bitRate: 128_000) : nil
        writer.add(video)
        writer.add(system.input)
        if let voice = self.microphone {
            voice.input.marksOutputTrackAsEnabled = false
            writer.add(voice.input)
            let group = AVAssetWriterInputGroup(inputs: [system.input, voice.input], defaultInput: system.input)
            if writer.canAdd(group) { writer.add(group) }
        }
    }

    /// Start with FRAME, the picture of the screen now, else with the next
    /// frame of the stream. Returns when the first frame is written.
    func start(with frame: @escaping @Sendable () -> CVPixelBuffer?) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !ended, writer.startWriting() else {
                    ended = true
                    continuation.resume(throwing: writer.error ?? CaptureError.notReady)
                    return
                }
                startWaiter = continuation
                if let frame = frame() { append(frame, at: CMClockGetTime(CMClockGetHostTimeClock())) }
                queue.asyncAfter(deadline: .now() + 5) { [self] in
                    if startWaiter != nil { fail(CaptureError.stopped("The capture did not start.")) }
                }
            }
        }
    }

    /// Finish the file; returns whether it has sound from the microphone.
    func finish() async throws -> Bool {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            queue.async { [self] in
                guard !ended, startTime != nil else {
                    fail(CaptureError.notReady)
                    continuation.resume(throwing: writer.error ?? CaptureError.notReady)
                    return
                }
                finishWaiter = continuation
                stopTime = CMClockGetTime(CMClockGetHostTimeClock())
                // The sound arrives later than the picture: wait for its end.
                queue.asyncAfter(deadline: .now() + 0.6) { [self] in close() }
            }
        }
    }

    /// Stop a take that did not start yet.
    func abort(_ error: Error) {
        queue.async { [self] in if startTime == nil { fail(error) } }
    }

    // MARK: Samples, on `queue`

    func append(_ buffer: CVPixelBuffer, at time: CMTime) {
        guard !ended, stopTime == nil else { return }
        var time = time
        if startTime == nil {
            writer.startSession(atSourceTime: time)
            startTime = time
        } else if let last = lastFrame?.time {
            // A frame from just before the start still shows the newest picture.
            time = max(time, last + CMTime(value: 1, timescale: 1000))
        }
        write(buffer, at: time)
        if let waiter = startWaiter, !ended {
            startWaiter = nil
            waiter.resume()
        }
    }

    private func write(_ buffer: CVPixelBuffer, at time: CMTime) {
        guard video.isReadyForMoreMediaData else { return }
        guard pixels.append(buffer, withPresentationTime: time) else {
            fail(writer.error ?? CaptureError.stopped("The take cannot be written."))
            return
        }
        lastFrame = (buffer, time)
    }

    /// Write the last picture again at TIME: the stream sends a frame only
    /// when the picture changes.
    private func holdFrame(at time: CMTime) {
        guard !ended, let lastFrame, time > lastFrame.time else { return }
        write(lastFrame.buffer, at: time)
    }

    func append(systemSound sample: CMSampleBuffer) {
        // The sound never pauses: it keeps the time of a still picture. At
        // least 10 frames a second: ffmpeg makes a copy longer by one average
        // frame, which is seconds for a file with only a few frames.
        if stopTime == nil, let last = lastFrame?.time {
            let time = sample.presentationTimeStamp
            if (time - last).seconds >= 0.1 { holdFrame(at: time) }
        }
        append(sample, to: system)
    }

    func append(microphone sample: CMSampleBuffer) {
        if let microphone { append(sample, to: microphone) }
    }

    private func append(_ sample: CMSampleBuffer, to track: AudioTrack) {
        guard !ended, let startTime else { return }
        let start = sample.presentationTimeStamp
        let end = start + sample.duration
        guard end > startTime else { return }
        track.end = end
        if let stopTime, start >= stopTime {
            closeIfComplete()
            return
        }
        track.waiting.append(sample)
        guard track.drain() else {
            fail(writer.error ?? CaptureError.stopped("The sound cannot be written."))
            return
        }
        closeIfComplete()
    }

    private func closeIfComplete() {
        guard let stopTime, system.end >= stopTime, microphone.map({ $0.end >= stopTime }) ?? true else { return }
        close()
    }

    private func close() {
        guard !ended, let stopTime else { return }
        holdFrame(at: stopTime - CMTime(value: 1, timescale: CMTimeScale(frameRate)))
        guard !ended else { return }
        guard system.drain(), microphone?.drain() ?? true else {
            fail(writer.error ?? CaptureError.stopped("The sound cannot be written."))
            return
        }
        ended = true
        lastFrame = nil
        let hasMicrophone = microphone?.hasSamples ?? false
        writer.endSession(atSourceTime: stopTime)
        for input in writer.inputs { input.markAsFinished() }
        let waiter = finishWaiter
        finishWaiter = nil
        writer.finishWriting { [self] in
            if writer.status == .completed {
                waiter?.resume(returning: hasMicrophone)
            } else {
                waiter?.resume(throwing: writer.error ?? CaptureError.stopped("The take cannot be saved."))
            }
        }
    }

    private func fail(_ error: Error) {
        guard !ended else { return }
        ended = true
        lastFrame = nil
        if let waiter = startWaiter {
            startWaiter = nil
            writer.cancelWriting()
            waiter.resume(throwing: error)
        } else if let waiter = finishWaiter {
            finishWaiter = nil
            waiter.resume(throwing: error)
        } else {
            onFailure?(error)
        }
    }
}
