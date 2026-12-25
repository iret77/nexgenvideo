import AppKit
import AVFoundation
import NexGenEngine

@MainActor
enum FullflowAcceptanceFixture {
    struct Failure: Error, LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    static func writeTone(to url: URL, duration: Double) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(duration * 48000)),
              let samples = buffer.floatChannelData?[0] else { throw Failure("Audio fixture allocation failed.") }
        buffer.frameLength = buffer.frameCapacity
        for index in 0..<Int(buffer.frameLength) {
            let t = Double(index) / 48000
            let sweep = t * t / duration
            let carrier = 0.65 * sin(2 * .pi * (173 * t + 71 * sweep))
                + 0.25 * sin(2 * .pi * (421 * t + 137 * sweep))
                + 0.1 * sin(2 * .pi * (997 * t + 293 * sweep))
            let envelope = 0.012 + 0.008 * (0.5 + 0.5 * sin(2 * .pi * (0.31 * t + 0.017 * t * t)))
            let beatTime = t.truncatingRemainder(dividingBy: 0.5)
            let click = beatTime < 0.04 ? 0.6 * exp(-40 * beatTime) * sin(2 * .pi * 1000 * beatTime) : 0
            let fade = min(1, min(t, duration - t) / 0.01)
            samples[index] = Float((carrier * envelope + click) * fade)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    static func writeReference(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 180,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw Failure("Reference allocation failed.") }
        // Fixture pixels must stay fixed when the app theme changes.
        let pixels = context.cgContext
        pixels.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
        pixels.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        pixels.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        pixels.fill(CGRect(x: 140, y: 70, width: 40, height: 40))
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw Failure("Reference encoding failed.") }
        try data.write(to: url)
    }

    static func writeVideo(to url: URL, duration: Double, fps: Int, warm: Bool) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320, AVVideoHeightKey: 180])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure("Video fixture writer failed.") }
        writer.startSession(atSourceTime: .zero)
        let frameCount = Int(ceil(duration * Double(fps)))
        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? Failure("Video fixture writer stopped.") }
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixel: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel) == kCVReturnSuccess,
                  let pixel else { throw Failure("Video fixture pixel allocation failed.") }
            CVPixelBufferLockBaseAddress(pixel, [])
            guard let context = CGContext(data: CVPixelBufferGetBaseAddress(pixel), width: 320, height: 180,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
                CVPixelBufferUnlockBaseAddress(pixel, [])
                throw Failure("Video fixture graphics allocation failed.")
            }
            context.setFillColor(warm ? CGColor(red: 0.85, green: 0.2, blue: 0.05, alpha: 1)
                : CGColor(red: 0.05, green: 0.2, blue: 0.85, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 80 + 120 * Double(frame) / Double(max(1, frameCount - 1)), y: 65, width: 50, height: 50))
            CVPixelBufferUnlockBaseAddress(pixel, [])
            guard adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(frame), timescale: Int32(fps))) else {
                throw writer.error ?? Failure("Video fixture append failed.")
            }
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(frameCount), timescale: Int32(fps)))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure("Video fixture completion failed.") }
    }
}
