import Foundation

/// 256-tap Blackman-Harris low-pass, 32:1, four DSD bytes per PCM frame.
/// Output rate is the DSD rate divided by 32 (88.2 kHz for DSD64).
final class DSDPCMReader: PCMReader {
    let sampleRate: Double
    let duration: Double
    var position: Double { source.position }
    var readErrorCount: Int64 { source.readErrorCount }

    private static let decimationBytes = 4
    private static let filterBytes = 32
    private static let filterTaps = 256

    /// Built per instance from the source rate: the 26 kHz cutoff must be
    /// normalised against the actual DSD rate. A table built for 2.8224 MHz
    /// and reused for DSD128/256/512 lets the cutoff drift to 52/104/208 kHz,
    /// so the 32:1 decimation leaks HF noise into the output.
    private let firTable: [Float]

    private static func buildFIRTable(dsdSampleRate: Double) -> [Float] {
        let cutoffHz = 26_000.0
        let normalizedCutoff = cutoffHz / dsdSampleRate
        let center = Double(filterTaps - 1) / 2.0
        let denom = Double(filterTaps - 1)
        var taps = [Double](repeating: 0, count: filterTaps)
        var sum = 0.0
        for k in 0..<filterTaps {
            let x = Double(k) - center
            let sinc = x == 0
                ? 2.0 * normalizedCutoff
                : sin(2.0 * .pi * normalizedCutoff * x) / (.pi * x)
            let phase = 2.0 * .pi * Double(k) / denom
            let window = 0.35875
                - 0.48829 * cos(phase)
                + 0.14128 * cos(2.0 * phase)
                - 0.01168 * cos(3.0 * phase)
            let h = sinc * window
            taps[k] = h
            sum += h
        }
        if sum != 0 {
            for k in 0..<filterTaps { taps[k] /= sum }
        }
        var table = [Float](repeating: 0, count: filterBytes * 256)
        for byteIdx in 0..<filterBytes {
            let tapBase = byteIdx * 8
            let tableBase = byteIdx * 256
            for byteVal in 0..<256 {
                var acc = 0.0
                for bit in 0..<8 {
                    let isOne = ((byteVal >> (7 - bit)) & 1) != 0
                    acc += taps[tapBase + bit] * (isOne ? 1.0 : -1.0)
                }
                table[tableBase + byteVal] = Float(acc)
            }
        }
        return table
    }

    private let source: DSDByteSource
    private var carryLeft = [UInt8](repeating: dsdSilenceByte, count: filterBytes)
    private var carryRight = [UInt8](repeating: dsdSilenceByte, count: filterBytes)
    private var stageLeft: [UInt8] = []
    private var stageRight: [UInt8] = []

    /// Bytes read from the source but not yet consumed by the decimator.
    /// Source reads are not required to be aligned to a four-byte PCM frame.
    private var pendingLeft: [UInt8] = []
    private var pendingRight: [UInt8] = []
    private var pendingCount = 0
    private var sourceEOF = false
    private var sourceFailed = false

    init(source: DSDByteSource) {
        self.source = source
        firTable = Self.buildFIRTable(dsdSampleRate: Double(source.dsdRate))
        sampleRate = Double(source.dsdRate) / 32.0
        duration = source.duration
    }

    func seek(to seconds: Double) -> Bool {
        guard source.seek(to: seconds) else { return false }
        for i in 0..<Self.filterBytes {
            carryLeft[i] = dsdSilenceByte
            carryRight[i] = dsdSilenceByte
        }
        pendingLeft.removeAll(keepingCapacity: true)
        pendingRight.removeAll(keepingCapacity: true)
        pendingCount = 0
        sourceEOF = false
        sourceFailed = false
        return true
    }

    func read(left outLeft: UnsafeMutablePointer<Float>, right outRight: UnsafeMutablePointer<Float>, frames maxFrames: Int) -> Int {
        guard maxFrames > 0, !sourceFailed else { return 0 }
        var produced = 0

        while produced < maxFrames && !sourceFailed {
            let remaining = maxFrames - produced
            let frames = min(pendingCount / Self.decimationBytes, remaining)
            if frames > 0 {
                produced += processPending(
                    frames: frames,
                    outLeft: outLeft.advanced(by: produced),
                    outRight: outRight.advanced(by: produced)
                )
            }
            if produced == maxFrames {
                break
            }
            if sourceEOF {
                // Pad only a genuine final partial frame. Short reads during
                // playback stay pending and are completed by a later read.
                if pendingCount > 0 {
                    while pendingCount < Self.decimationBytes {
                        pendingLeft.append(dsdSilenceByte)
                        pendingRight.append(dsdSilenceByte)
                        pendingCount += 1
                    }
                    produced += processPending(
                        frames: 1,
                        outLeft: outLeft.advanced(by: produced),
                        outRight: outRight.advanced(by: produced)
                    )
                }
                break
            }

            let requestedBytes = remaining * Self.decimationBytes
            var readLeft = [UInt8](repeating: dsdSilenceByte, count: requestedBytes)
            var readRight = [UInt8](repeating: dsdSilenceByte, count: requestedBytes)
            let errorsBefore = source.readErrorCount
            let got = readLeft.withUnsafeMutableBufferPointer { leftBuffer in
                readRight.withUnsafeMutableBufferPointer { rightBuffer in
                    source.readBytes(
                        left: leftBuffer.baseAddress!,
                        right: rightBuffer.baseAddress!,
                        count: requestedBytes
                    )
                }
            }
            let byteCount = min(max(got, 0), requestedBytes)
            if source.readErrorCount > errorsBefore {
                // Do not pad or emit a partial frame after a decoder error.
                // The engine observes readErrorCount and stops playback.
                sourceFailed = true
                break
            }
            if byteCount > 0 {
                pendingLeft.append(contentsOf: readLeft.prefix(byteCount))
                pendingRight.append(contentsOf: readRight.prefix(byteCount))
                pendingCount += byteCount
            } else {
                sourceEOF = true
            }
        }
        return produced
    }

    /// Consumes complete frames from the pending input and preserves the FIR
    /// history. Any bytes beyond `frames` remain pending for the next call.
    private func processPending(
        frames: Int,
        outLeft: UnsafeMutablePointer<Float>,
        outRight: UnsafeMutablePointer<Float>
    ) -> Int {
        let consumed = frames * Self.decimationBytes
        guard frames > 0, pendingCount >= consumed else { return 0 }
        let needed = Self.filterBytes + consumed
        if stageLeft.count < needed {
            stageLeft = [UInt8](repeating: dsdSilenceByte, count: needed)
            stageRight = [UInt8](repeating: dsdSilenceByte, count: needed)
        }

        for i in 0..<Self.filterBytes {
            stageLeft[i] = carryLeft[i]
            stageRight[i] = carryRight[i]
        }
        for i in 0..<consumed {
            stageLeft[Self.filterBytes + i] = pendingLeft[i]
            stageRight[Self.filterBytes + i] = pendingRight[i]
        }

        firTable.withUnsafeBufferPointer { lutBuf in
            stageLeft.withUnsafeBufferPointer { leftBuffer in
                stageRight.withUnsafeBufferPointer { rightBuffer in
                    let lut = lutBuf.baseAddress!
                    let srcLeft = leftBuffer.baseAddress!
                    let srcRight = rightBuffer.baseAddress!
                    for frame in 0..<frames {
                        let base = frame * Self.decimationBytes
                        var accLeft: Float = 0
                        var accRight: Float = 0
                        for b in 0..<Self.filterBytes {
                            let row = lut.advanced(by: b * 256)
                            accLeft += row[Int(srcLeft[base + b])]
                            accRight += row[Int(srcRight[base + b])]
                        }
                        outLeft[frame] = accLeft
                        outRight[frame] = accRight
                    }
                }
            }
        }

        // The last filterBytes bytes of the consumed region become the next
        // carry. This is the same sliding window used by the macOS decoder.
        let consumedEnd = Self.filterBytes + consumed
        for i in 0..<Self.filterBytes {
            let src = consumedEnd - Self.filterBytes + i
            carryLeft[i] = src >= 0 && src < stageLeft.count
                ? stageLeft[src]
                : dsdSilenceByte
            carryRight[i] = src >= 0 && src < stageRight.count
                ? stageRight[src]
                : dsdSilenceByte
        }

        pendingLeft.removeSubrange(0..<consumed)
        pendingRight.removeSubrange(0..<consumed)
        pendingCount -= consumed
        return frames
    }
}
