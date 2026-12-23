import AppKit
import AVFoundation
import CoreImage
import Foundation
import ScreenCaptureKit

@main
struct RecordingCheck {
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FrameTakeCheck-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        if CommandLine.arguments.contains("--capture-fixture") {
            try await captureFixture(to: folder.appendingPathComponent("window.mp4"))
            return
        }
        let compositor = Compositor()
        for (label, mic, system) in [("silent", false, false), ("mic", true, false),
                                      ("system", false, true), ("mixed", true, true)] {
            let url = folder.appendingPathComponent(label + ".mp4")
            var layout = Layout()
            layout.backdrop = .custom
            layout.customColor = CIColor(red: 0.1, green: 0.2, blue: 0.9)
            layout.cameraShape = mic ? .square : .circle
            let options = RecordingOptions(resolution: .hd, microphone: mic, systemAudio: system, layout: layout)
            let writer = try MovieWriter(destination: url, options: options)
            let green = CIImage(color: CIColor(red: 0.1, green: 0.85, blue: 0.17))
                .cropped(to: CGRect(x: 0, y: 0, width: 1024, height: 600))
            let red = CIImage(color: CIColor(red: 0.92, green: 0.18, blue: 0.16))
                .cropped(to: CGRect(x: 0, y: 0, width: 640, height: 480))
            let frame = compositor.frame(screen: green, camera: red, size: options.resolution.size, layout: layout)
            let anchor = CMTime(seconds: 400, preferredTimescale: 48_000)
            for index in 0..<31 {
                let mediaTime = anchor + CMTime(value: Int64(index), timescale: 30)
                let hostTime = index < 15 ? mediaTime : mediaTime + CMTime(value: 3, timescale: 1)
                if index == 15 {
                    writer.setPaused(true, at: mediaTime)
                    writer.setPaused(false, at: hostTime)
                }
                writer.appendVideo(frame, at: hostTime, compositor: compositor)
                if mic {
                    let sample = try tone(channels: 1, frequency: 440, time: hostTime, offset: index * 1600)
                    writer.appendAudio(sample, type: .microphone)
                }
                if system {
                    let sample = try tone(channels: 2, frequency: 880, time: hostTime, offset: index * 1600)
                    writer.appendAudio(sample, type: .audio)
                }
                try await Task.sleep(for: .milliseconds(6))
            }
            let output = try await writer.finish()
            let asset = AVURLAsset(url: output)
            let video = try await asset.loadTracks(withMediaType: .video)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let duration = try await asset.load(.duration).seconds
            guard video.count == 1, audio.count == (mic || system ? 1 : 0),
                  try await video[0].load(.naturalSize) == CGSize(width: 1280, height: 720),
                  (0.95...1.2).contains(duration) else {
                throw RecorderError.message("\(label) check failed: duration \(duration), audio tracks \(audio.count).")
            }
            let generator = AVAssetImageGenerator(asset: asset)
            let decoded = try await generator.image(at: .zero).image
            try verifyColors(in: decoded)
            if let track = audio.first {
                try verifyAudio(asset: asset, track: track, expectsMic: mic, expectsSystem: system)
            }
            print("\(label): MP4 decoded, 1280×720, \(audio.count) audio track(s), \(String(format: "%.2f", duration))s")
        }
    }

    @MainActor
    private static func captureFixture(to output: URL) async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let window = NSWindow(contentRect: CGRect(x: 50, y: 50, width: 720, height: 400),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = "FrameTake Test Pattern"
        window.level = .floating
        window.backgroundColor = NSColor(srgbRed: 0.08, green: 0.33, blue: 0.38, alpha: 1)
        window.center()
        window.orderFrontRegardless()
        let timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { _ in
            let shade = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.3) < 0.15 ? 0.30 : 0.34
            window.backgroundColor = NSColor(srgbRed: 0.08, green: shade, blue: 0.44, alpha: 1)
        }
        defer { timer.invalidate(); window.close() }
        try await Task.sleep(for: .seconds(1))
        guard CGPreflightScreenCaptureAccess() else {
            throw RecorderError.message("Allow Screen Recording for the terminal to run the optional live window check.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard let source = content.windows.first(where: { Int($0.windowID) == window.windowNumber }) else { throw RecorderError.message("The dedicated test fixture window is missing.") }
        let filter = SCContentFilter(desktopIndependentWindow: source)
        let artworkFolder = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            .appendingPathComponent("FrameTake.app/Contents/Resources/Backdrops")
        let backdrop = Backdrop.harbourDusk
        guard let name = backdrop.assetName,
              let artwork = loadBackdrop(from: artworkFolder.appendingPathComponent(name + ".webp")) else {
            throw RecorderError.message("Build FrameTake before running the live window check.")
        }
        let layout = Layout(backdrop: backdrop, image: artwork, padding: 0.15)
        let session = CaptureSession(options: RecordingOptions(resolution: .hd, cursor: false, layout: layout),
                                     preview: { _ in }, interrupted: { print($0.localizedDescription) })
        try await session.start(filter: filter, destination: output)
        try await Task.sleep(for: .seconds(2))
        guard let file = try await session.stop() else { throw RecorderError.message("No live video was saved.") }
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration).seconds
        let image = try await AVAssetImageGenerator(asset: asset).image(at: .zero).image
        let teal = try pixel(in: image, x: 640, y: 360)
        guard duration > 1, image.width == 1280, image.height == 720,
              teal[1] > teal[0] + 8, teal[2] > teal[1] else {
            throw RecorderError.message("The live recording did not contain the expected teal fixture.")
        }

        let compositor = Compositor()
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let background = compositor.background(in: bounds, layout: layout)
        guard let reference = compositor.context.createCGImage(background, from: bounds) else {
            throw RecorderError.message("Could not render the reference background.")
        }
        for x in [120, 640, 1160] {
            let expected = try pixel(in: reference, x: x, y: 22)
            let actual = try pixel(in: image, x: x, y: 22)
            guard zip(expected, actual).allSatisfy({ abs($0 - $1) < 20 }) else {
                throw RecorderError.message("The exported artwork did not match the preview at x=\(x).")
            }
        }
        print("live window: decoded the test window and \(backdrop.rawValue) backdrop from the MP4 (\(duration)s)")
    }

    private static func pixel(in image: CGImage, x: Int, y: Int) throws -> [Int] {
        let area = CGRect(x: x - 3, y: y - 3, width: 6, height: 6)
        guard let sample = image.cropping(to: area),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw RecorderError.message("Could not read a decoded pixel.")
        }
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (0..<3).map { Int(data[$0]) }
    }

    private static func verifyColors(in image: CGImage) throws {
        guard let context = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 1280 * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw RecorderError.message("Could not read decoded pixels.")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
        for (x, y, expectedChannel) in [(10, 10, 2), (640, 360, 1), (1170, 609, 0)] {
            let pixel = data.advanced(by: (1280 * y + x) * 4)
            guard (0..<3).filter({ $0 != expectedChannel }).allSatisfy({
                Int(pixel[expectedChannel]) - Int(pixel[$0]) > 55
            }) else {
                throw RecorderError.message("Wrong canvas color at \(x), \(y): \(pixel[0]), \(pixel[1]), \(pixel[2]).")
            }
        }
    }

    private static func verifyAudio(asset: AVAsset, track: AVAssetTrack, expectsMic: Bool, expectsSystem: Bool) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? RecorderError.message("Could not decode audio.") }
        var samples: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let block = sample.dataBuffer,
                  let description = sample.formatDescription,
                  let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { continue }
            var bytes = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
            let status = bytes.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            guard status == noErr, format.mSampleRate == 48_000 else { throw RecorderError.message("Invalid PCM audio.") }
            samples.append(contentsOf: stride(from: 0, to: bytes.count, by: Int(format.mChannelsPerFrame)).map {
                Double(bytes[$0]) / Double(Int16.max)
            })
        }
        guard reader.status == .completed, samples.count > 40_000 else {
            throw reader.error ?? RecorderError.message("The decoded audio was too short.")
        }
        func amplitude(_ frequency: Double) -> Double {
            let segment = samples[4800..<28_800]
            var sine = 0.0
            var cosine = 0.0
            for (index, sample) in segment.enumerated() {
                let angle = Double(index) * 2 * Double.pi * frequency / 48_000
                sine += sample * sin(angle)
                cosine += sample * cos(angle)
            }
            return 2 * hypot(sine, cosine) / Double(segment.count)
        }
        guard (amplitude(440) > 0.04) == expectsMic, (amplitude(880) > 0.04) == expectsSystem else {
            throw RecorderError.message("An expected audio source was missing from the decoded export.")
        }
    }

    private static func tone(channels: Int, frequency: Double, time: CMTime, offset: Int) throws -> CMSampleBuffer {
        let frames = 1600
        let byteCount = frames * channels * MemoryLayout<Int16>.size
        var format = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(channels * 2), mFramesPerPacket: 1, mBytesPerFrame: UInt32(channels * 2),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 16, mReserved: 0
        )
        var description: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &format,
              layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
              extensions: nil, formatDescriptionOut: &description) == noErr, let description else {
            throw RecorderError.message("Could not describe PCM input.")
        }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
              blockLength: byteCount, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
              offsetToData: 0, dataLength: byteCount, flags: 0, blockBufferOut: &block) == noErr, let block else {
            throw RecorderError.message("Could not allocate PCM input.")
        }
        let values: [Int16] = (0..<(frames * channels)).map { index in
            let phase = Double(index / channels + offset) * 2 * Double.pi * frequency / 48_000
            return Int16(sin(phase) * 8500)
        }
        let status = values.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
        }
        var result: CMSampleBuffer?
        guard status == noErr, CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: description,
            sampleCount: frames, presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &result
        ) == noErr, let result else { throw RecorderError.message("Could not create PCM sample.") }
        return result
    }
}
