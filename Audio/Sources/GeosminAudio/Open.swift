import Foundation

enum OpenedAudio {
    case pcm(PCMReader, TrackFacts)
    case dsd(DSDByteSource, TrackFacts)
}

func openAudio(url: URL, sacdTrack: Int?) throws -> OpenedAudio {
    let ext = url.pathExtension.lowercased()
    if ext == "iso" {
        guard SACDCatalog.isSACD(url) else {
            throw AudioFailure(message: "\(url.lastPathComponent) is not a stereo SACD ISO")
        }
        let track = sacdTrack ?? 1
        let bytes = try SACDBytes(url: url, trackNumber: track)
        let facts = TrackFacts(
            kind: "SACD",
            detail: "DSD64 stereo",
            fileRate: Double(bytes.dsdRate),
            pcmRate: Double(bytes.dsdRate) / 32.0,
            duration: bytes.duration,
            dsdRate: bytes.dsdRate
        )
        return .dsd(bytes, facts)
    }
    if ext == "dsf" || ext == "dff" {
        let file = try DSDFile(url: url)
        let facts = TrackFacts(
            kind: dsdName(file.dsdRate),
            detail: dsdDetail(file.dsdRate),
            fileRate: Double(file.dsdRate),
            pcmRate: Double(file.dsdRate) / 32.0,
            duration: file.duration,
            dsdRate: file.dsdRate
        )
        return .dsd(file, facts)
    }
    if ext == "wv" {
        let file = try WavPackFile(url: url)
        if file.isDSD {
            let facts = TrackFacts(
                kind: dsdName(file.dsdRate),
                detail: "WavPack \(dsdDetail(file.dsdRate))",
                fileRate: Double(file.dsdRate),
                pcmRate: Double(file.dsdRate) / 32.0,
                duration: file.duration,
                dsdRate: file.dsdRate
            )
            return .dsd(WavPackDSD(file: file), facts)
        }
        let dxd = file.pcmRate >= 352_800
        let facts = TrackFacts(
            kind: dxd ? "DXD" : "WavPack",
            detail: "\(file.bits)-bit \(formatHz(file.pcmRate))",
            fileRate: file.pcmRate,
            pcmRate: file.pcmRate,
            duration: file.duration,
            dsdRate: nil
        )
        return .pcm(WavPackPCM(file: file), facts)
    }
    let file = try StandardPCM(url: url)
    let dxd = file.sampleRate >= 352_800
    let facts = TrackFacts(
        kind: dxd ? "DXD" : kindName(ext),
        detail: bitDetail(bits: file.sourceBits, rate: file.sampleRate),
        fileRate: file.sampleRate,
        pcmRate: file.sampleRate,
        duration: file.duration,
        dsdRate: nil
    )
    return .pcm(file, facts)
}

func pcmReader(from opened: OpenedAudio) -> PCMReader {
    switch opened {
    case .pcm(let reader, _): return reader
    case .dsd(let source, _): return DSDPCMReader(source: source)
    }
}

func dsdSource(from opened: OpenedAudio) -> DSDByteSource? {
    if case .dsd(let source, _) = opened { return source }
    return nil
}

private func kindName(_ ext: String) -> String {
    switch ext {
    case "flac": return "FLAC"
    case "m4a", "alac": return "ALAC"
    case "mp3": return "MP3"
    case "wav": return "WAV"
    case "aif", "aiff": return "AIFF"
    case "caf": return "CAF"
    case "aac": return "AAC"
    default: return "PCM"
    }
}

private func bitDetail(bits: Int, rate: Double) -> String {
    if bits > 0 { return "\(bits)-bit \(formatHz(rate))" }
    return formatHz(rate)
}

private func dsdDetail(_ rate: Int) -> String {
    String(format: "%.4f MHz", Double(rate) / 1_000_000)
}

public struct PCMPreview: Sendable {
    public let kind: String
    public let detail: String
    public let pcmRate: Double
    public let duration: Double
    public let frames: Int
    public let peak: Float
}

public func previewPCM(url: URL, sacdTrack: Int?, seconds: Double, start: Double = 0) throws -> PCMPreview {
    let opened = try openAudio(url: url, sacdTrack: sacdTrack)
    let facts: TrackFacts
    switch opened {
    case .pcm(_, let f), .dsd(_, let f): facts = f
    }
    let reader = pcmReader(from: opened)
    if start > 0 {
        guard reader.seek(to: start) else {
            throw AudioFailure(message: "Couldn't seek in \(url.lastPathComponent)")
        }
    }
    let chunk = 4096
    let left = UnsafeMutablePointer<Float>.allocate(capacity: chunk)
    let right = UnsafeMutablePointer<Float>.allocate(capacity: chunk)
    defer {
        left.deallocate()
        right.deallocate()
    }
    let target = max(1, Int(reader.sampleRate * seconds))
    var frames = 0
    var peak: Float = 0
    var nonFinite = 0
    while frames < target {
        let n = reader.read(left: left, right: right, frames: min(chunk, target - frames))
        if n == 0 { break }
        for i in 0..<n {
            let l = left[i]
            let r = right[i]
            if !l.isFinite || !r.isFinite { nonFinite += 1 }
            peak = max(peak, abs(l), abs(r))
        }
        frames += n
    }
    if nonFinite > 0 {
        throw AudioFailure(message: "Non-finite samples in \(url.lastPathComponent)")
    }
    guard reader.readErrorCount == 0 else {
        throw AudioFailure(message: "Couldn't decode \(url.lastPathComponent); the file may be corrupt")
    }
    return PCMPreview(
        kind: facts.kind,
        detail: facts.detail,
        pcmRate: reader.sampleRate,
        duration: facts.duration,
        frames: frames,
        peak: peak
    )
}

public func previewResampled(url: URL, sacdTrack: Int?, seconds: Double, start: Double = 0, outputRate: Double) throws -> PCMPreview {
    let opened = try openAudio(url: url, sacdTrack: sacdTrack)
    let facts: TrackFacts
    switch opened {
    case .pcm(_, let f), .dsd(_, let f): facts = f
    }
    let pull = ResamplingPull(reader: pcmReader(from: opened), outputRate: outputRate)
    if start > 0 {
        guard pull.seek(to: start) else {
            throw AudioFailure(message: "Couldn't seek in \(url.lastPathComponent)")
        }
    }
    let chunk = 2048
    let left = UnsafeMutablePointer<Float>.allocate(capacity: chunk)
    let right = UnsafeMutablePointer<Float>.allocate(capacity: chunk)
    defer {
        left.deallocate()
        right.deallocate()
    }
    let target = max(1, Int(outputRate * seconds))
    var frames = 0
    var peak: Float = 0
    while frames < target {
        let n = pull.read(left: left, right: right, frames: min(chunk, target - frames))
        if n == 0 { break }
        for i in 0..<n {
            peak = max(peak, abs(left[i]), abs(right[i]))
        }
        frames += n
    }
    guard pull.readErrorCount == 0 else {
        throw AudioFailure(message: "Couldn't decode \(url.lastPathComponent); the file may be corrupt")
    }
    return PCMPreview(
        kind: facts.kind,
        detail: facts.detail,
        pcmRate: outputRate,
        duration: facts.duration,
        frames: frames,
        peak: peak
    )
}

public struct DoPPreview: Sendable {
    public let carrier: Double
    public let frames: Int
    public let markersOK: Bool
}

public func previewDoP(url: URL, sacdTrack: Int?, frames wanted: Int) throws -> DoPPreview {
    let opened = try openAudio(url: url, sacdTrack: sacdTrack)
    guard let source = dsdSource(from: opened), let carrier = dopCarrier(dsdRate: source.dsdRate) else {
        throw AudioFailure(message: "\(url.lastPathComponent) is not DSD")
    }
    let packed = UnsafeMutablePointer<Int32>.allocate(capacity: wanted * 2)
    defer { packed.deallocate() }
    var phase = 0
    let got = packDoP(source: source, into: packed, frames: wanted, phase: &phase)
    guard source.readErrorCount == 0 else {
        throw AudioFailure(message: "Couldn't decode \(url.lastPathComponent); the file may be corrupt")
    }
    var ok = got == wanted && got > 0
    for i in 0..<got {
        let marker: UInt32 = (i & 1) == 0 ? 0x05 : 0xFA
        let leftTop = UInt32(bitPattern: packed[i * 2]) >> 24
        let rightTop = UInt32(bitPattern: packed[i * 2 + 1]) >> 24
        if leftTop != marker || rightTop != marker { ok = false }
    }
    return DoPPreview(carrier: carrier, frames: got, markersOK: ok)
}
