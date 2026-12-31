import CWavPack
import Foundation

final class WavPackFile {
    let context: OpaquePointer
    let channels: Int
    let isDSD: Bool
    let isFloat: Bool
    let dsdRate: Int
    let pcmRate: Double
    let bits: Int
    let duration: Double
    private let totalSamples: Int64
    private var currentSample: Int64 = 0
    private(set) var readErrorCount: Int64 = 0
    private var notedBitstreamErrors = 0

    init(url: URL) throws {
        var errorBuffer = [CChar](repeating: 0, count: 128)
        let flags = Int32(OPEN_WVC | OPEN_2CH_MAX | OPEN_DSD_NATIVE)
        guard let ctx = url.path.withCString({ WavpackOpenFileInput($0, &errorBuffer, flags, 0) }) else {
            let reason = String(cString: errorBuffer)
            throw AudioFailure(message: "Couldn't open WavPack \(url.lastPathComponent): \(reason)")
        }
        context = ctx
        let mode = WavpackGetMode(ctx)
        let qmode = WavpackGetQualifyMode(ctx)
        let ch = Int(WavpackGetNumChannels(ctx))
        let samples = WavpackGetNumSamples64(ctx)
        let rawRate = Double(WavpackGetSampleRate(ctx))
        guard ch >= 1, rawRate > 0 else {
            WavpackCloseFile(ctx)
            throw AudioFailure(message: "\(url.lastPathComponent) has an invalid WavPack stream header")
        }
        channels = ch
        totalSamples = max(samples, 0)
        isFloat = (mode & Int32(MODE_FLOAT)) != 0
        if (qmode & Int32(QMODE_DSD_AUDIO)) != 0 {
            isDSD = true
            dsdRate = Int(rawRate) * 8
            pcmRate = rawRate
            bits = 1
        } else {
            isDSD = false
            dsdRate = 0
            pcmRate = rawRate
            bits = Int(WavpackGetBitsPerSample(ctx))
        }
        duration = totalSamples > 0 ? Double(totalSamples) / rawRate : 0
    }

    deinit { WavpackCloseFile(context) }

    func readPCM(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        guard !isDSD, frames > 0 else { return 0 }
        let temp = UnsafeMutablePointer<Int32>.allocate(capacity: frames * channels)
        defer { temp.deallocate() }
        let unpacked = Int(WavpackUnpackSamples(context, temp, UInt32(frames)))
        noteBitstreamErrors()
        let divisor: Float
        if isFloat {
            divisor = 1
        } else if bits >= 32 {
            divisor = 2_147_483_648
        } else {
            divisor = Float(1 << max(bits - 1, 1))
        }
        for frame in 0..<unpacked {
            let base = frame * channels
            if isFloat {
                left[frame] = Float(bitPattern: UInt32(bitPattern: temp[base]))
                let r = channels > 1 ? temp[base + 1] : temp[base]
                right[frame] = Float(bitPattern: UInt32(bitPattern: r))
            } else {
                left[frame] = Float(temp[base]) / divisor
                let r = channels > 1 ? temp[base + 1] : temp[base]
                right[frame] = Float(r) / divisor
            }
        }
        currentSample += Int64(unpacked)
        return unpacked
    }

    func readDSD(left: UnsafeMutablePointer<UInt8>, right: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        guard isDSD, count > 0 else { return 0 }
        let temp = UnsafeMutablePointer<Int32>.allocate(capacity: count * channels)
        defer { temp.deallocate() }
        let unpacked = Int(WavpackUnpackSamples(context, temp, UInt32(count)))
        noteBitstreamErrors()
        for i in 0..<unpacked {
            let base = i * channels
            left[i] = UInt8(truncatingIfNeeded: temp[base])
            right[i] = channels > 1 ? UInt8(truncatingIfNeeded: temp[base + 1]) : left[i]
        }
        currentSample += Int64(unpacked)
        return unpacked
    }

    /// WavpackUnpackSamples records bitstream errors on the context instead
    /// of returning them. Count each new error once.
    private func noteBitstreamErrors() {
        let errors = Int(WavpackGetNumErrors(context))
        if errors > notedBitstreamErrors {
            readErrorCount += Int64(errors - notedBitstreamErrors)
            notedBitstreamErrors = errors
        }
    }

    func seek(to seconds: Double) -> Bool {
        let clamped = max(0, seconds)
        // WavpackSeekSample64 rejects sample >= total_samples, so a target at
        // the exact end fails; clamp to the last valid position instead.
        let limit = totalSamples > 0 ? totalSamples - 1 : 0
        let target: Int64
        if isDSD {
            let bytePos = min(Int64((clamped * pcmRate).rounded()), limit)
            target = bytePos - (bytePos % 2)
        } else {
            target = min(Int64((clamped * pcmRate).rounded()), limit)
        }
        guard WavpackSeekSample64(context, target) != 0 else { return false }
        currentSample = target
        return true
    }

    var position: Double {
        if isDSD { return pcmRate > 0 ? Double(currentSample) / pcmRate : 0 }
        return pcmRate > 0 ? Double(currentSample) / pcmRate : 0
    }
}

final class WavPackPCM: PCMReader {
    let sampleRate: Double
    let duration: Double
    var position: Double { file.position }
    var readErrorCount: Int64 { file.readErrorCount }
    private let file: WavPackFile

    init(file: WavPackFile) {
        self.file = file
        sampleRate = file.pcmRate
        duration = file.duration
    }

    func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        file.readPCM(left: left, right: right, frames: frames)
    }

    func seek(to seconds: Double) -> Bool { file.seek(to: seconds) }
}

final class WavPackDSD: DSDByteSource {
    let dsdRate: Int
    let duration: Double
    var position: Double { file.position }
    var readErrorCount: Int64 { file.readErrorCount }
    private let file: WavPackFile

    init(file: WavPackFile) {
        self.file = file
        dsdRate = file.dsdRate
        duration = file.duration
    }

    func readBytes(left: UnsafeMutablePointer<UInt8>, right: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        file.readDSD(left: left, right: right, count: count)
    }

    func seek(to seconds: Double) -> Bool { file.seek(to: seconds) }
}

public struct WavPackFacts: Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var albumArtist: String
    public var composer: String
    public var genre: String
    public var year: Int
    public var trackNumber: Int
    public var sampleRate: Double
    public var bits: Int
    public var duration: Double
}

public func readWavPackFacts(_ url: URL) -> WavPackFacts? {
    var errorBuffer = [CChar](repeating: 0, count: 128)
    let flags = Int32(OPEN_TAGS | OPEN_WVC | OPEN_2CH_MAX | OPEN_DSD_NATIVE | OPEN_NO_CHECKSUM)
    guard let context = url.path.withCString({ WavpackOpenFileInput($0, &errorBuffer, flags, 0) }) else { return nil }
    defer { WavpackCloseFile(context) }
    let qualify = WavpackGetQualifyMode(context)
    let rate = Double(WavpackGetSampleRate(context))
    guard rate > 0 else { return nil }
    let samples = WavpackGetNumSamples64(context)
    let dsd = (qualify & Int32(QMODE_DSD_AUDIO)) != 0
    func tag(_ names: String...) -> String {
        for name in names {
            var buffer = [CChar](repeating: 0, count: 2048)
            let count = name.withCString { WavpackGetTagItem(context, $0, &buffer, Int32(buffer.count)) }
            guard count > 0 else { continue }
            let value = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        return ""
    }
    let yearText = tag("Year", "Date")
    let trackText = tag("Track")
    return WavPackFacts(
        title: tag("Title"),
        artist: tag("Artist"),
        album: tag("Album"),
        albumArtist: tag("Album Artist", "AlbumArtist"),
        composer: tag("Composer"),
        genre: tag("Genre"),
        year: Int(yearText.prefix(4)) ?? 0,
        trackNumber: Int(trackText.prefix { $0.isNumber }) ?? 0,
        sampleRate: dsd ? rate * 8 : rate,
        bits: dsd ? 1 : Int(WavpackGetBitsPerSample(context)),
        duration: samples > 0 ? Double(samples) / rate : 0
    )
}
