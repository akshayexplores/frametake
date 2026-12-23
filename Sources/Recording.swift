@preconcurrency import AVFoundation
import CoreImage
import ScreenCaptureKit

enum RecorderError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): text }
    }
}

struct RecordingOptions {
    var resolution = Resolution.fullHD
    var fps = 30
    var camera: AVCaptureDevice?
    var microphone = false
    var microphoneID: String?
    var systemAudio = false
    var cursor = true
    var layout = Layout()
}

final class MovieWriter {
    let destination: URL
    private let temporary: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let microphone: AVAssetWriterInput?
    private let systemAudio: AVAssetWriterInput?
    private let combineAudio: Bool
    private let frameDuration: CMTime
    private var lastVideoTime = CMTime.invalid
    private var origin = CMTime.invalid
    private var pauseStart: CMTime?
    private var resumedAt = CMTime.invalid
    private var pausedDuration = CMTime.zero

    var failure: Error? { writer.error }

    init(destination: URL, options: RecordingOptions) throws {
        self.destination = destination
        frameDuration = CMTime(value: 1, timescale: CMTimeScale(options.fps))
        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        combineAudio = options.microphone && options.systemAudio
        temporary = directory.appendingPathComponent(".frametake-\(UUID().uuidString)")
            .appendingPathExtension(combineAudio ? "mov" : "mp4")
        writer = try AVAssetWriter(outputURL: temporary, fileType: combineAudio ? .mov : .mp4)
        let size = options.resolution.size
        let rate = Int(size.width * size.height) * options.fps / 6
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: rate,
                AVVideoExpectedSourceFrameRateKey: options.fps,
                AVVideoMaxKeyFrameIntervalKey: options.fps * 2
            ]
        ])
        video.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ])
        microphone = options.microphone ? Self.audioInput(channels: 1) : nil
        systemAudio = options.systemAudio ? Self.audioInput(channels: 2) : nil
        for input in [video, microphone, systemAudio].compactMap({ $0 }) {
            guard writer.canAdd(input) else { throw RecorderError.message("The selected recording format is unavailable.") }
            writer.add(input)
        }
        guard writer.startWriting() else { throw writer.error ?? RecorderError.message("Could not open the recording file.") }
        writer.startSession(atSourceTime: .zero)
    }

    func appendVideo(_ image: CIImage, at hostTime: CMTime, compositor: Compositor) {
        guard pauseStart == nil, video.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { return }
        if !origin.isValid { origin = hostTime }
        let time = hostTime - origin - pausedDuration
        if lastVideoTime.isValid, time <= lastVideoTime { return }
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) == kCVReturnSuccess,
              let buffer else { return }
        compositor.context.render(image, to: buffer, bounds: image.extent, colorSpace: compositor.colorSpace)
        if adaptor.append(buffer, withPresentationTime: time) { lastVideoTime = time }
    }

    func appendAudio(_ sample: CMSampleBuffer, type: SCStreamOutputType) {
        let input = type == .microphone ? microphone : systemAudio
        guard let input, input.isReadyForMoreMediaData, origin.isValid, pauseStart == nil else { return }
        let sampleTime = sample.presentationTimeStamp
        guard sampleTime >= origin, !resumedAt.isValid || sampleTime >= resumedAt else { return }

        var count = 0
        guard CMSampleBufferGetSampleTimingInfoArray(
            sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count
        ) == noErr, count > 0 else { return }
        var timing = Array(repeating: CMSampleTimingInfo(), count: count)
        guard CMSampleBufferGetSampleTimingInfoArray(
            sample, entryCount: count, arrayToFill: &timing, entriesNeededOut: nil
        ) == noErr else { return }
        let offset = origin + pausedDuration
        for index in timing.indices {
            timing[index].presentationTimeStamp = timing[index].presentationTimeStamp - offset
            if timing[index].decodeTimeStamp.isValid {
                timing[index].decodeTimeStamp = timing[index].decodeTimeStamp - offset
            }
        }
        var adjusted: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault, sampleBuffer: sample, sampleTimingEntryCount: count,
            sampleTimingArray: &timing, sampleBufferOut: &adjusted
        ) == noErr, let adjusted else { return }
        input.append(adjusted)
    }

    func setPaused(_ paused: Bool, at time: CMTime) {
        if paused, pauseStart == nil {
            pauseStart = time
        } else if !paused, let start = pauseStart {
            if origin.isValid { pausedDuration = pausedDuration + (time - start) }
            resumedAt = time
            pauseStart = nil
        }
    }

    func finish() async throws -> URL {
        guard lastVideoTime.isValid, writer.status == .writing else {
            let error = writer.error ?? RecorderError.message("No video frames were captured. Keep the source visible and try again.")
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        // Leave the session open for the last audio packet, which can extend slightly
        // beyond the last video frame.
        if microphone == nil, systemAudio == nil {
            writer.endSession(atSourceTime: lastVideoTime + frameDuration)
        }
        video.markAsFinished()
        microphone?.markAsFinished()
        systemAudio?.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: temporary)
            throw writer.error ?? RecorderError.message("The recording could not be saved.")
        }
        if combineAudio {
            do {
                try await exportMixedAudio()
            } catch {
                let recovery = destination.deletingPathExtension().appendingPathExtension("mov")
                do {
                    try FileManager.default.moveItem(at: temporary, to: recovery)
                } catch {
                    let visibleRecovery = destination.deletingLastPathComponent().appendingPathComponent(temporary.lastPathComponent)
                    throw RecorderError.message("MP4 export failed. The original audio tracks are in \(visibleRecovery.path).")
                }
                throw RecorderError.message("MP4 export failed. A local MOV with separate audio tracks was saved as \(recovery.lastPathComponent).")
            }
        } else {
            do {
                try FileManager.default.moveItem(at: temporary, to: destination)
            } catch {
                throw RecorderError.message("The finished recording is still available at \(temporary.path).")
            }
        }
        return destination
    }

    func discard() {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: temporary)
    }

    private func exportMixedAudio() async throws {
        let asset = AVURLAsset(url: temporary)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let preset = tracks.count > 1 ? AVAssetExportPresetHighestQuality : AVAssetExportPresetPassthrough
        guard let export = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw RecorderError.message("The recording could not be converted to MP4.")
        }
        if tracks.count > 1 {
            let mix = AVMutableAudioMix()
            mix.inputParameters = tracks.map { track in
                let parameters = AVMutableAudioMixInputParameters(track: track)
                parameters.setVolume(0.65, at: .zero)
                return parameters
            }
            export.audioMix = mix
        }
        let output = destination.deletingLastPathComponent()
            .appendingPathComponent(".frametake-export-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        try await export.export(to: output, as: .mp4)
        try FileManager.default.moveItem(at: output, to: destination)
        try? FileManager.default.removeItem(at: temporary)
    }

    private static func audioInput(channels: Int) -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: channels == 1 ? 96_000 : 160_000
        ])
        input.expectsMediaDataInRealTime = true
        return input
    }
}

// Capture callbacks and frame/writer state belong to queue. The model serializes
// session start and stop, and the camera queue runs the blocking camera calls.
final class CaptureSession: NSObject, SCStreamOutput, SCStreamDelegate,
                            AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.frametake.capture", qos: .userInitiated)
    private let cameraQueue = DispatchQueue(label: "local.frametake.camera", qos: .userInitiated)
    private let compositor = Compositor()
    private let options: RecordingOptions
    private let preview: (CGImage) -> Void
    private let interrupted: (Error) -> Void

    private var stream: SCStream?
    private var cameraSession: AVCaptureSession?
    private var timer: DispatchSourceTimer?
    private var screen: CIImage?
    private var camera: CIImage?
    private var writer: MovieWriter?
    private var layout: Layout
    private var lastPreview = 0.0
    private var awaitingFrameSince = 0.0
    private var notified = false
    private var paused = false
    private var windowCapture = false

    init(options: RecordingOptions, preview: @escaping (CGImage) -> Void, interrupted: @escaping (Error) -> Void) {
        self.options = options
        self.preview = preview
        self.interrupted = interrupted
        layout = options.layout
        super.init()
    }

    func start(filter: SCContentFilter, destination: URL?) async throws {
        let configuration = SCStreamConfiguration()
        let points = filter.contentRect.size
        let output = destination == nil ? CGSize(width: 1280, height: 720) : options.resolution.size
        let density = CGFloat(filter.pointPixelScale)
        let sourceWidth = points.width > 0 && density > 0 ? points.width * density : output.width
        let sourceHeight = points.height > 0 && density > 0 ? points.height * density : output.height
        let scale = min(1, output.width / sourceWidth, output.height / sourceHeight)
        configuration.width = max(2, Int(sourceWidth * scale) / 2 * 2)
        configuration.height = max(2, Int(sourceHeight * scale) / 2 * 2)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.fps))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.queueDepth = 4
        configuration.showsCursor = options.cursor
        configuration.ignoreShadowsSingleWindow = true
        configuration.capturesAudio = destination != nil && options.systemAudio
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.captureMicrophone = destination != nil && options.microphone
        configuration.microphoneCaptureDeviceID = options.microphoneID
        windowCapture = filter.style == .window

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        self.stream = stream
        do {
            if let device = options.camera { try await startCamera(device) }
            if let destination {
                let movie = try MovieWriter(destination: destination, options: options)
                queue.sync { writer = movie }
            }
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if configuration.capturesAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
            if configuration.captureMicrophone {
                try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
            }
            try await stream.startCapture()
            queue.async { [self] in
                self.awaitingFrameSince = Self.hostTime.seconds
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                let rate = destination == nil ? 12 : self.options.fps
                timer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / rate), leeway: .milliseconds(2))
                timer.setEventHandler { [weak self] in self?.render(size: output) }
                self.timer = timer
                timer.resume()
            }
        } catch {
            self.stream = nil
            await stopCamera()
            queue.sync {
                writer?.discard()
                writer = nil
                screen = nil
                camera = nil
            }
            throw error
        }
    }

    func setLayout(_ layout: Layout) {
        queue.async { self.layout = layout }
    }

    func setPaused(_ paused: Bool) {
        queue.async {
            self.paused = paused
            self.writer?.setPaused(paused, at: Self.hostTime)
        }
    }

    func stop() async throws -> URL? {
        // Detach the writer before stopping delivery so queued preview/audio callbacks cannot append
        // while the file is being finalized.
        let movie = queue.sync {
            notified = true
            timer?.cancel()
            timer = nil
            let current = writer
            writer = nil
            return current
        }
        if let stream { try? await stream.stopCapture() }
        stream = nil
        await stopCamera()
        queue.sync { screen = nil; camera = nil }
        return try await movie?.finish()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .screen:
            guard let attachments = (CMSampleBufferGetSampleAttachmentsArray(
                    sampleBuffer, createIfNecessary: false
                  ) as? [[SCStreamFrameInfo: Any]])?.first,
                  let rawStatus = attachments[.status] as? Int,
                  let status = SCFrameStatus(rawValue: rawStatus) else { return }
            if status == .blank || status == .suspended {
                if screen != nil { awaitingFrameSince = Self.hostTime.seconds }
                screen = nil
                return
            }
            guard status == .complete || status == .started, let buffer = sampleBuffer.imageBuffer else { return }
            var image = CIImage(cvPixelBuffer: buffer)
            if windowCapture, let content = attachments[.contentRect] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: content),
               let density = attachments[.scaleFactor] as? CGFloat {
                let pixels = rect.applying(CGAffineTransform(scaleX: density, y: density))
                let flipped = CGRect(x: pixels.minX, y: image.extent.height - pixels.maxY,
                                     width: pixels.width, height: pixels.height)
                let crop = flipped.intersection(image.extent)
                if !crop.isEmpty { image = image.cropped(to: crop) }
            }
            screen = image
        case .audio, .microphone:
            writer?.appendAudio(sampleBuffer, type: type)
        @unknown default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.report(error) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if let buffer = sampleBuffer.imageBuffer { camera = CIImage(cvPixelBuffer: buffer) }
    }

    private func render(size: CGSize) {
        if let failure = writer?.failure {
            report(failure)
            return
        }
        guard !notified else { return }
        let now = Self.hostTime
        guard let screen, options.camera == nil || camera != nil else {
            if now.seconds - awaitingFrameSince > 8 {
                report(RecorderError.message("No frames arrived from the selected screen or camera. Check the source and try again."))
            }
            return
        }
        let shouldPreview = now.seconds - lastPreview >= 0.125
        guard shouldPreview || (writer != nil && !paused) else { return }
        let frame = compositor.frame(screen: screen, camera: camera, size: size, layout: layout)
        writer?.appendVideo(frame, at: now, compositor: compositor)
        if shouldPreview, let image = compositor.thumbnail(frame) {
            lastPreview = now.seconds
            preview(image)
        }
    }

    private func report(_ error: Error) {
        guard !notified else { return }
        notified = true
        interrupted(error)
    }

    private func startCamera(_ device: AVCaptureDevice) async throws {
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        session.sessionPreset = .vga640x480
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw RecorderError.message("The selected camera is unavailable.")
        }
        session.addInput(input)
        session.addOutput(output)
        cameraSession = session
        await withCheckedContinuation { continuation in
            cameraQueue.async {
                session.startRunning()
                continuation.resume()
            }
        }
        guard session.isRunning else { throw RecorderError.message("The camera could not start.") }
    }

    private func stopCamera() async {
        guard let session = cameraSession else { return }
        cameraSession = nil
        await withCheckedContinuation { continuation in
            cameraQueue.async {
                session.stopRunning()
                continuation.resume()
            }
        }
    }

    private static var hostTime: CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
}
