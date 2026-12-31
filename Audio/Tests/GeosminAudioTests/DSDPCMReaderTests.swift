import XCTest
@testable import GeosminAudio

final class DSDPCMReaderTests: XCTestCase {
    func testUnalignedSourceReadsMatchAlignedReads() {
        let bytes = (0..<64).map { UInt8(($0 * 37 + 11) & 0xff) }
        let aligned = decode(bytes, maxChunk: bytes.count)
        let dripped = decode(bytes, maxChunk: 3)

        XCTAssertEqual(dripped.errors, 0)
        XCTAssertEqual(dripped.left.count, aligned.left.count)
        XCTAssertEqual(dripped.right.count, aligned.right.count)
        for (actual, expected) in zip(dripped.left, aligned.left) {
            XCTAssertEqual(actual, expected, accuracy: 1e-6)
        }
        for (actual, expected) in zip(dripped.right, aligned.right) {
            XCTAssertEqual(actual, expected, accuracy: 1e-6)
        }
    }

    func testFinalPartialFrameIsPaddedOnlyAtEOF() {
        let bytes = (0..<5).map { UInt8(($0 * 19 + 3) & 0xff) }
        let aligned = decode(bytes, maxChunk: bytes.count)
        let dripped = decode(bytes, maxChunk: 2)

        XCTAssertEqual(aligned.left.count, 2)
        XCTAssertEqual(dripped.left.count, aligned.left.count)
        for (actual, expected) in zip(dripped.left, aligned.left) {
            XCTAssertEqual(actual, expected, accuracy: 1e-6)
        }
        XCTAssertEqual(dripped.errors, 0)
    }

    func testSeekClearsPendingBytesAndFilterHistory() {
        let bytes = (0..<64).map { UInt8(($0 * 23 + 5) & 0xff) }
        let rightBytes = bytes.map { UInt8(255 - Int($0)) }
        let source = MockDSDSource(left: bytes, right: rightBytes, maxChunk: 3)
        let reader = DSDPCMReader(source: source)

        // Three-byte source chunks leave a two-byte remainder after the first
        // one-frame output. A seek must discard that remainder and the FIR
        // history rather than combining them with the new position.
        XCTAssertEqual(readOne(reader).count, 1)
        XCTAssertTrue(reader.seek(to: 0))

        let freshSource = MockDSDSource(left: bytes, right: rightBytes, maxChunk: 3)
        let freshReader = DSDPCMReader(source: freshSource)
        let actual = readOne(reader)
        let expected = readOne(freshReader)
        XCTAssertEqual(actual.count, expected.count)
        for (actualSample, expectedSample) in zip(actual, expected) {
            XCTAssertEqual(actualSample, expectedSample, accuracy: 1e-6)
        }
    }

    func testSourceReadErrorIsExposed() {
        let bytes = (0..<8).map { UInt8($0 + 1) }
        let source = MockDSDSource(
            left: bytes,
            right: bytes,
            maxChunk: 4,
            failAfterReads: 1
        )
        let reader = DSDPCMReader(source: source)
        var left = [Float](repeating: 0, count: 1)
        var right = [Float](repeating: 0, count: 1)

        let first = left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                reader.read(left: leftBuffer.baseAddress!, right: rightBuffer.baseAddress!, frames: 1)
            }
        }
        XCTAssertEqual(first, 1)
        let second = left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                reader.read(left: leftBuffer.baseAddress!, right: rightBuffer.baseAddress!, frames: 1)
            }
        }
        XCTAssertEqual(second, 0)
        XCTAssertEqual(reader.readErrorCount, 1)
    }

    private func readOne(_ reader: DSDPCMReader) -> [Float] {
        var left = [Float](repeating: 0, count: 1)
        var right = [Float](repeating: 0, count: 1)
        let count = left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                reader.read(left: leftBuffer.baseAddress!, right: rightBuffer.baseAddress!, frames: 1)
            }
        }
        return Array(left.prefix(count))
    }

    private func decode(_ bytes: [UInt8], maxChunk: Int) -> (left: [Float], right: [Float], errors: Int64) {
        let rightBytes = bytes.map { UInt8(255 - Int($0)) }
        let source = MockDSDSource(left: bytes, right: rightBytes, maxChunk: maxChunk)
        let reader = DSDPCMReader(source: source)
        var leftOutput: [Float] = []
        var rightOutput: [Float] = []

        for _ in 0..<1000 {
            var left = [Float](repeating: 0, count: 16)
            var right = [Float](repeating: 0, count: 16)
            let count = left.withUnsafeMutableBufferPointer { leftBuffer in
                right.withUnsafeMutableBufferPointer { rightBuffer in
                    reader.read(left: leftBuffer.baseAddress!, right: rightBuffer.baseAddress!, frames: 16)
                }
            }
            if count == 0 { break }
            leftOutput.append(contentsOf: left.prefix(count))
            rightOutput.append(contentsOf: right.prefix(count))
        }
        return (leftOutput, rightOutput, source.readErrorCount)
    }
}

private final class MockDSDSource: DSDByteSource {
    let dsdRate = 2_822_400
    let duration: Double
    var position: Double { Double(cursor) * 8.0 / Double(dsdRate) }
    private(set) var readErrorCount: Int64 = 0

    private let left: [UInt8]
    private let right: [UInt8]
    private let maxChunk: Int
    private let failAfterReads: Int?
    private var cursor = 0
    private var readCalls = 0

    init(left: [UInt8], right: [UInt8], maxChunk: Int, failAfterReads: Int? = nil) {
        self.left = left
        self.right = right
        self.maxChunk = max(1, maxChunk)
        self.failAfterReads = failAfterReads
        duration = Double(left.count) * 8.0 / Double(dsdRate)
    }

    func readBytes(left outLeft: UnsafeMutablePointer<UInt8>, right outRight: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        if let failAfterReads, readCalls >= failAfterReads {
            readErrorCount += 1
            return 0
        }
        readCalls += 1
        guard cursor < left.count, cursor < right.count, count > 0 else { return 0 }
        let byteCount = min(min(count, maxChunk), min(left.count - cursor, right.count - cursor))
        for i in 0..<byteCount {
            outLeft[i] = left[cursor + i]
            outRight[i] = right[cursor + i]
        }
        cursor += byteCount
        return byteCount
    }

    func seek(to seconds: Double) -> Bool {
        cursor = min(left.count, max(0, Int((seconds * Double(dsdRate) / 8).rounded())))
        return true
    }
}
