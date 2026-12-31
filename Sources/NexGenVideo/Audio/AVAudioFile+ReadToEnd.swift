import AVFoundation
import Foundation

extension AVAudioFile {
    struct IncompleteReadError: LocalizedError {
        let position: AVAudioFramePosition
        let length: AVAudioFramePosition
        var errorDescription: String? { "The audio stopped at sample \(position) of \(length)." }
    }

    /// Every frame from the current position to the end, in the processing format.
    /// `read(into:)` may return fewer frames than the buffer holds before the end of the file, so one call can lose the tail.
    func readToEnd(blockSize: AVAudioFrameCount = 65_536) throws -> AVAudioPCMBuffer {
        let remaining = length - framePosition
        guard remaining > 0 else { throw IncompleteReadError(position: framePosition, length: length) }
        guard let capacity = AVAudioFrameCount(exactly: remaining),
              let whole = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: capacity),
              let block = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: max(1, min(blockSize, capacity))) else {
            throw CocoaError(.fileReadTooLarge)
        }
        let bytesPerFrame = Int(processingFormat.streamDescription.pointee.mBytesPerFrame)
        var filled: AVAudioFrameCount = 0
        while filled < capacity {
            try read(into: block, frameCount: min(block.frameCapacity, capacity - filled))
            guard block.frameLength > 0 else { throw IncompleteReadError(position: framePosition, length: length) }
            // The buffer lists describe `frameLength` bytes, so the target grows before its planes are read.
            whole.frameLength = filled + block.frameLength
            let source = UnsafeMutableAudioBufferListPointer(block.mutableAudioBufferList)
            let target = UnsafeMutableAudioBufferListPointer(whole.mutableAudioBufferList)
            for plane in 0..<source.count {
                guard let from = source[plane].mData, let to = target[plane].mData else {
                    throw IncompleteReadError(position: framePosition, length: length)
                }
                memcpy(to + Int(filled) * bytesPerFrame, from, Int(block.frameLength) * bytesPerFrame)
            }
            filled += block.frameLength
        }
        return whole
    }
}
