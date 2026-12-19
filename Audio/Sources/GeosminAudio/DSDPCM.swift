import Foundation

/// 256-tap Blackman-Harris low-pass, 32:1, four DSD bytes per PCM frame.
/// Output rate is the DSD rate divided by 32 (88.2 kHz for DSD64).
final class DSDPCMReader: PCMReader {
    let sampleRate: Double
    let duration: Double
    var position: Double { source.position }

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

    init(source: DSDByteSource) {
        self.source = source
        firTable = Self.buildFIRTable(dsdSampleRate: Double(source.dsdRate))
        sampleRate = Double(source.dsdRate) / 32.0
        duration = source.duration
    }

    func seek(to seconds: Double) -> Bool {
        let ok = source.seek(to: seconds)
        if ok {
            for i in 0..<Self.filterBytes {
                carryLeft[i] = dsdSilenceByte
                carryRight[i] = dsdSilenceByte
            }
        }
        return ok
    }

    func read(left outLeft: UnsafeMutablePointer<Float>, right outRight: UnsafeMutablePointer<Float>, frames maxFrames: Int) -> Int {
        guard maxFrames > 0 else { return 0 }
        let requestedBytes = maxFrames * Self.decimationBytes
        let neededStage = Self.filterBytes + requestedBytes
        if stageLeft.count < neededStage {
            stageLeft = [UInt8](repeating: dsdSilenceByte, count: neededStage)
            stageRight = [UInt8](repeating: dsdSilenceByte, count: neededStage)
        }
        for i in 0..<Self.filterBytes {
            stageLeft[i] = carryLeft[i]
            stageRight[i] = carryRight[i]
        }
        let gotBytes = stageLeft.withUnsafeMutableBufferPointer { lBuf in
            stageRight.withUnsafeMutableBufferPointer { rBuf in
                source.readBytes(
                    left: lBuf.baseAddress!.advanced(by: Self.filterBytes),
                    right: rBuf.baseAddress!.advanced(by: Self.filterBytes),
                    count: requestedBytes
                )
            }
        }
        guard gotBytes > 0 else { return 0 }
        let frames = (gotBytes + Self.decimationBytes - 1) / Self.decimationBytes
        let paddedBytes = frames * Self.decimationBytes
        if paddedBytes > gotBytes {
            for i in gotBytes..<paddedBytes {
                stageLeft[Self.filterBytes + i] = dsdSilenceByte
                stageRight[Self.filterBytes + i] = dsdSilenceByte
            }
        }
        firTable.withUnsafeBufferPointer { lutBuf in
            stageLeft.withUnsafeBufferPointer { lBuf in
                stageRight.withUnsafeBufferPointer { rBuf in
                    let lut = lutBuf.baseAddress!
                    let srcL = lBuf.baseAddress!
                    let srcR = rBuf.baseAddress!
                    for frame in 0..<frames {
                        let base = frame * Self.decimationBytes
                        var accL: Float = 0
                        var accR: Float = 0
                        for b in 0..<Self.filterBytes {
                            let row = lut.advanced(by: b * 256)
                            accL += row[Int(srcL[base + b])]
                            accR += row[Int(srcR[base + b])]
                        }
                        outLeft[frame] = accL
                        outRight[frame] = accR
                    }
                }
            }
        }
        for i in 0..<Self.filterBytes {
            carryLeft[i] = stageLeft[paddedBytes + i]
            carryRight[i] = stageRight[paddedBytes + i]
        }
        return frames
    }
}
