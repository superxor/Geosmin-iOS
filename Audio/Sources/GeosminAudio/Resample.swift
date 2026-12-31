import AVFoundation
import Foundation

final class ResamplingPull {
    struct Segment {
        let reader: PCMReader
        let maxSourceFrames: Int64?
    }

    private var reader: PCMReader
    let sourceRate: Double
    let outputRate: Double
    private let passthrough: Bool
    private var converter: AVAudioConverter?
    private let inFormat: AVAudioFormat
    private let outFormat: AVAudioFormat
    private var sourceFramesInTrack: Int64 = 0
    private var maxSourceFrames: Int64?
    private var trackStartOutputFrame: Int64
    private var endedCurrent = false
    private var converterErrorCount: Int64 = 0
    /// Includes failures from the current source and the resampler. The
    /// decode loop uses this to distinguish an error from a clean EOF.
    var readErrorCount: Int64 { reader.readErrorCount + converterErrorCount }
    /// Invoked on the decode thread at the exact end of the current track.
    /// Returning a segment with the same source sample rate continues decoding without resetting the resampler.
    var onTrackEnd: ((_ boundaryOutputFrame: Int64, _ currentReader: PCMReader) -> Segment?)?

    init(
        reader: PCMReader,
        outputRate: Double,
        maxSourceFrames: Int64? = nil,
        startOutputFrame: Int64 = 0
    ) {
        self.reader = reader
        sourceRate = reader.sampleRate
        self.outputRate = outputRate
        self.maxSourceFrames = maxSourceFrames
        trackStartOutputFrame = startOutputFrame
        passthrough = abs(reader.sampleRate - outputRate) < 1
        inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: reader.sampleRate, channels: 2, interleaved: false)!
        outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outputRate, channels: 2, interleaved: false)!
        if !passthrough {
            converter = AVAudioConverter(from: inFormat, to: outFormat)
        }
    }

    func seek(to seconds: Double, maxSourceFrames: Int64? = nil, outputFrame: Int64 = 0) -> Bool {
        // Do not reset the converter or playback position state until the
        // source has accepted the seek. A failed seek must leave the current
        // playback position intact.
        guard reader.seek(to: seconds) else { return false }
        converter?.reset()
        converterErrorCount = 0
        sourceFramesInTrack = 0
        self.maxSourceFrames = maxSourceFrames
        trackStartOutputFrame = outputFrame
        endedCurrent = false
        return true
    }

    private func readSource(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        var total = 0
        while total < frames && !endedCurrent {
            var want = frames - total
            if let limit = maxSourceFrames {
                let remaining = limit - sourceFramesInTrack
                if remaining <= 0 {
                    if !advanceSameRate() { break }
                    continue
                }
                want = min(want, Int(min(Int64(Int.max), remaining)))
            }
            let got = reader.read(left: left.advanced(by: total), right: right.advanced(by: total), frames: want)
            sourceFramesInTrack += Int64(got)
            total += got
            if reader.readErrorCount > 0 {
                // Never splice a successor after a decoder failure: doing so
                // would hide the corrupt track and play the queue as if it
                // had completed normally.
                endedCurrent = true
                break
            }
            let hitLimit = maxSourceFrames.map { sourceFramesInTrack >= $0 } ?? false
            if got == 0 || hitLimit {
                // A short positive read is not EOF. Keep filling the request;
                // only a zero-frame read may advance to the next track.
                if !advanceSameRate() { break }
            }
        }
        return total
    }

    private func advanceSameRate() -> Bool {
        let boundary = trackStartOutputFrame + Int64((Double(sourceFramesInTrack) * outputRate / sourceRate).rounded())
        if let next = onTrackEnd?(boundary, reader), abs(next.reader.sampleRate - sourceRate) < 1 {
            reader = next.reader
            maxSourceFrames = next.maxSourceFrames
            sourceFramesInTrack = 0
            trackStartOutputFrame = boundary
            endedCurrent = false
            return true
        }
        endedCurrent = true
        return false
    }

    func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        if passthrough {
            return readSource(left: left, right: right, frames: frames)
        }
        guard let converter else { return 0 }
        let capacity = AVAudioFrameCount(max(frames, 1))
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return 0 }
        outBuffer.frameLength = capacity
        var error: NSError?
        let input: AVAudioConverterInputBlock = { [weak self, inFormat] packets, status in
            guard let self else {
                status.pointee = .endOfStream
                return nil
            }
            if self.endedCurrent {
                status.pointee = .endOfStream
                return nil
            }
            let need = max(1, Int(packets))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(need)),
                  let channels = buffer.floatChannelData else {
                status.pointee = .noDataNow
                return nil
            }
            let got = self.readSource(left: channels[0], right: channels[1], frames: need)
            buffer.frameLength = AVAudioFrameCount(got)
            status.pointee = got == 0 ? .endOfStream : .haveData
            return buffer
        }
        let status = converter.convert(to: outBuffer, error: &error, withInputFrom: input)
        if status == .error || error != nil {
            converterErrorCount += 1
        }
        let n = min(frames, Int(outBuffer.frameLength))
        guard n > 0, let channels = outBuffer.floatChannelData else { return 0 }
        left.update(from: channels[0], count: n)
        right.update(from: channels[1], count: n)
        return n
    }
}
