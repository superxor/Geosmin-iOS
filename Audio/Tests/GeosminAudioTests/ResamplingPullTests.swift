import XCTest
@testable import GeosminAudio

final class ResamplingPullTests: XCTestCase {
    func testShortPositiveReadsDoNotAdvanceTrack() {
        let reader = ShortPCMReader(values: [0.1, 0.2, 0.3, 0.4], maxChunk: 1)
        let pull = ResamplingPull(reader: reader, outputRate: reader.sampleRate)
        var advanced = false
        pull.onTrackEnd = { _, _ in
            advanced = true
            return nil
        }
        var left = [Float](repeating: 0, count: 4)
        var right = [Float](repeating: 0, count: 4)

        let count = left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                pull.read(left: leftBuffer.baseAddress!, right: rightBuffer.baseAddress!, frames: 4)
            }
        }

        XCTAssertEqual(count, 4)
        XCTAssertEqual(left, [0.1, 0.2, 0.3, 0.4])
        XCTAssertEqual(right, left)
        XCTAssertFalse(advanced, "A short positive read must not be treated as EOF")
    }

    func testDecoderErrorIsExposedWithoutAdvancingTrack() {
        let reader = ShortPCMReader(values: [0.1, 0.2], maxChunk: 1, failAfterReads: 1)
        let pull = ResamplingPull(reader: reader, outputRate: reader.sampleRate)
        var advanced = false
        pull.onTrackEnd = { _, _ in
            advanced = true
            return nil
        }
        var left = [Float](repeating: 0, count: 2)
        var right = [Float](repeating: 0, count: 2)

        let count = left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                pull.read(left: leftBuffer.baseAddress!, right: rightBuffer.baseAddress!, frames: 2)
            }
        }

        XCTAssertEqual(count, 1)
        XCTAssertEqual(pull.readErrorCount, 1)
        XCTAssertFalse(advanced, "A decoder failure must not be treated as a clean track boundary")
    }
}

private final class ShortPCMReader: PCMReader {
    let sampleRate = 44_100.0
    let duration: Double
    private(set) var position: Double = 0
    private(set) var readErrorCount: Int64 = 0

    private let values: [Float]
    private let maxChunk: Int
    private let failAfterReads: Int?
    private var cursor = 0
    private var readCalls = 0

    init(values: [Float], maxChunk: Int, failAfterReads: Int? = nil) {
        self.values = values
        self.maxChunk = max(1, maxChunk)
        self.failAfterReads = failAfterReads
        duration = Double(values.count) / sampleRate
    }

    func read(left outLeft: UnsafeMutablePointer<Float>, right outRight: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        if let failAfterReads, readCalls >= failAfterReads {
            readErrorCount += 1
            return 0
        }
        readCalls += 1
        guard cursor < values.count, frames > 0 else { return 0 }
        let count = min(min(frames, maxChunk), values.count - cursor)
        for i in 0..<count {
            outLeft[i] = values[cursor + i]
            outRight[i] = values[cursor + i]
        }
        cursor += count
        position = Double(cursor) / sampleRate
        return count
    }

    func seek(to seconds: Double) -> Bool {
        cursor = min(values.count, max(0, Int((seconds * sampleRate).rounded())))
        position = Double(cursor) / sampleRate
        return true
    }
}
