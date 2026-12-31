import Foundation

final class DSDFile: DSDByteSource {
    let dsdRate: Int
    let duration: Double
    private(set) var position: Double = 0
    private(set) var readErrorCount: Int64 = 0

    private let handle: FileHandle
    private let blockSize: Int
    private let dataStart: UInt64
    private let validBytes: Int
    private let reverseBits: Bool
    private var byteCursor = 0
    private var loadedBlock = -1
    private var leftBlock = Data()
    private var rightBlock = Data()

    init(url: URL) throws {
        let ext = url.pathExtension.lowercased()
        if ext == "dff" {
            let parsed = try Self.parseDFF(url)
            handle = parsed.handle
            dsdRate = parsed.rate
            blockSize = parsed.blockSize
            dataStart = parsed.dataStart
            validBytes = parsed.validBytes
            reverseBits = false
        } else {
            let parsed = try Self.parseDSF(url)
            handle = parsed.handle
            dsdRate = parsed.rate
            blockSize = parsed.blockSize
            dataStart = parsed.dataStart
            validBytes = parsed.validBytes
            reverseBits = true
        }
        duration = Double(validBytes) * 8.0 / Double(dsdRate)
    }

    func readBytes(left: UnsafeMutablePointer<UInt8>, right: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        guard count > 0 else { return 0 }
        if !reverseBits && blockSize == 4096 && dataStart > 0 {
            return readInterleaved(left: left, right: right, count: count)
        }
        var produced = 0
        while produced < count && byteCursor < validBytes {
            guard loadBlock(byteCursor / blockSize) else { break }
            let start = byteCursor % blockSize
            let n = min(count - produced, blockSize - start, validBytes - byteCursor)
            for i in 0..<n {
                let leftByte = start + i < leftBlock.count ? leftBlock[start + i] : 0
                let rightByte = start + i < rightBlock.count ? rightBlock[start + i] : 0
                if reverseBits {
                    left[produced + i] = bitReverse[Int(leftByte)]
                    right[produced + i] = bitReverse[Int(rightByte)]
                } else {
                    left[produced + i] = leftByte
                    right[produced + i] = rightByte
                }
            }
            produced += n
            byteCursor += n
        }
        position = Double(byteCursor) * 8.0 / Double(dsdRate)
        return produced
    }

    func seek(to seconds: Double) -> Bool {
        // Nearest byte, not truncated; the word-boundary snap below limits
        // the difference, but rounding is strictly closer.
        var byte = Int((max(0, seconds) * Double(dsdRate) / 8).rounded())
        byte = min(byte, validBytes)
        byteCursor = byte - (byte % 2)
        loadedBlock = -1
        position = Double(byteCursor) * 8.0 / Double(dsdRate)
        return true
    }

    private func readInterleaved(left: UnsafeMutablePointer<UInt8>, right: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        let available = max(0, validBytes - byteCursor)
        let n = min(count, available)
        guard n > 0 else { return 0 }
        do {
            try handle.seek(toOffset: dataStart + UInt64(byteCursor * 2))
        } catch {
            readErrorCount += 1
            return 0
        }
        let data = handle.readData(ofLength: n * 2)
        if data.count < n * 2 {
            readErrorCount += 1
        }
        let pairs = data.count / 2
        for i in 0..<pairs {
            left[i] = data[i * 2]
            right[i] = data[i * 2 + 1]
        }
        byteCursor += pairs
        position = Double(byteCursor) * 8.0 / Double(dsdRate)
        return pairs
    }

    @discardableResult
    private func loadBlock(_ block: Int) -> Bool {
        guard block != loadedBlock else { return true }
        let blockStart = block * blockSize
        let expected = min(blockSize, validBytes - blockStart)
        guard expected > 0 else { return true }
        let offset = dataStart + UInt64(blockStart * 2)
        do {
            try handle.seek(toOffset: offset)
        } catch {
            readErrorCount += 1
            loadedBlock = -1
            return false
        }
        // DSF stores planar left/right blocks. Only the declared bytes in the
        // final block are required; a short final block is not an error.
        leftBlock = handle.readData(ofLength: expected)
        rightBlock = handle.readData(ofLength: expected)
        guard leftBlock.count == expected, rightBlock.count == expected else {
            readErrorCount += 1
            leftBlock = Data()
            rightBlock = Data()
            loadedBlock = -1
            return false
        }
        loadedBlock = block
        return true
    }

    private struct Parsed {
        let handle: FileHandle
        let rate: Int
        let blockSize: Int
        let dataStart: UInt64
        let validBytes: Int
    }

    private static func parseDSF(_ url: URL) throws -> Parsed {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw AudioFailure(message: "Couldn't open \(url.lastPathComponent)")
        }
        let header = handle.readData(ofLength: 96)
        guard header.count >= 96, header.prefix(4) == Data("DSD ".utf8) else {
            throw AudioFailure(message: "\(url.lastPathComponent) is not a DSF file")
        }
        let channels = Int(loadUnalignedLE(header, 52) as UInt32)
        let rate = Int(loadUnalignedLE(header, 56) as UInt32)
        let samples = loadUnalignedLE(header, 64) as UInt64
        let block = Int(loadUnalignedLE(header, 72) as UInt32)
        guard channels == 2, rate > 0, block > 0 else {
            throw AudioFailure(message: "\(url.lastPathComponent) is not stereo DSD")
        }
        guard header.subdata(in: 80..<84) == Data("data".utf8) else {
            throw AudioFailure(message: "\(url.lastPathComponent) has no DSD data chunk")
        }
        // A declared sample count that exceeds the real file must produce an
        // error, not garbage duration math downstream.
        if let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int, fileSize >= 92 {
            guard samples / 8 <= UInt64(fileSize - 92) else {
                throw AudioFailure(message: "\(url.lastPathComponent) has a malformed DSF header")
            }
        }
        return Parsed(handle: handle, rate: rate, blockSize: block, dataStart: 92, validBytes: Int(samples / 8))
    }

    private static func parseDFF(_ url: URL) throws -> Parsed {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw AudioFailure(message: "Couldn't open \(url.lastPathComponent)")
        }
        let form = handle.readData(ofLength: 16)
        guard form.count >= 16, form.prefix(4) == Data("FRM8".utf8), form.subdata(in: 12..<16) == Data("DSD ".utf8) else {
            throw AudioFailure(message: "\(url.lastPathComponent) is not a DSDIFF file")
        }
        var rate = 0
        var dataStart: UInt64 = 0
        var dataBytes = 0
        while true {
            let chunk = handle.readData(ofLength: 12)
            guard chunk.count == 12 else { break }
            let id = String(data: chunk.prefix(4), encoding: .ascii) ?? ""
            let size = loadUnalignedBE(chunk, 4) as UInt64
            // Malformed sizes must error cleanly, not trap the Int conversions
            // (readData below, dataBytes, and the child cursor math).
            guard size <= UInt64(Int.max) else {
                throw AudioFailure(message: "\(url.lastPathComponent) has a malformed DSDIFF header")
            }
            let start = handle.offsetInFile
            if id == "PROP" {
                let body = handle.readData(ofLength: Int(size))
                if let text = String(data: body, encoding: .ascii), text.contains("DST ") {
                    throw AudioFailure(message: "\(url.lastPathComponent) is DST-compressed DSD")
                }
                var cursor = 4
                while cursor + 12 <= body.count {
                    let child = String(data: body.subdata(in: cursor..<cursor + 4), encoding: .ascii) ?? ""
                    let childSize = loadUnalignedBE(body, cursor + 4) as UInt64
                    guard childSize <= UInt64(Int.max - 16) else {
                        throw AudioFailure(message: "\(url.lastPathComponent) has a malformed DSDIFF header")
                    }
                    if child == "FS  ", cursor + 16 <= body.count {
                        rate = Int(loadUnalignedBE(body, cursor + 12) as UInt32)
                    }
                    if child == "CHNL", childSize >= 2, cursor + 14 <= body.count {
                        // DSDIFF 1.5 spec 3.2.2: big-endian u16 channel count,
                        // then one 4-byte channel ID per channel. This reader
                        // only handles interleaved stereo; a multichannel file
                        // would play scrambled with a doubled duration, so
                        // refuse it like the DSF parser does.
                        let numChannels = Int(loadUnalignedBE(body, cursor + 12) as UInt16)
                        guard numChannels == 2 else {
                            throw AudioFailure(message: "\(url.lastPathComponent) is not stereo DSD")
                        }
                    }
                    cursor += 12 + Int(childSize) + (childSize % 2 == 1 ? 1 : 0)
                }
            } else if id == "DST " {
                throw AudioFailure(message: "\(url.lastPathComponent) is DST-compressed DSD")
            } else if id == "DSD " {
                dataStart = start
                dataBytes = Int(size)
                // The declared data length must fit in the real file, or the
                // duration math downstream would be working on garbage.
                if let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int, fileSize >= Int(dataStart) {
                    guard UInt64(fileSize - Int(dataStart)) >= size else {
                        throw AudioFailure(message: "\(url.lastPathComponent) has a malformed DSDIFF header")
                    }
                }
                break
            } else {
                try? handle.seek(toOffset: start + size + (size % 2 == 1 ? 1 : 0))
            }
        }
        guard rate > 0, dataBytes > 0 else {
            throw AudioFailure(message: "\(url.lastPathComponent) has no uncompressed DSD audio")
        }
        return Parsed(handle: handle, rate: rate, blockSize: 4096, dataStart: dataStart, validBytes: dataBytes / 2)
    }
}
