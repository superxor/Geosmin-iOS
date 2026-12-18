import Foundation
import GeosminAudio

struct ParsedTags {
    var title = ""
    var artist = ""
    var album = ""
    var albumArtist = ""
    var composer = ""
    var genre = ""
    var year: Int?
    var trackNumber: Int?
    var duration = 0.0
    var sampleRate = 0.0
    var bits = 0
}

enum FileTags {
    static func read(_ url: URL) -> ParsedTags {
        switch url.pathExtension.lowercased() {
        case "flac": return flac(url)
        case "dsf": return dsf(url)
        case "dff": return dff(url)
        case "wv": return wavPack(url)
        case "wav": return wav(url)
        case "aif", "aiff": return aiff(url)
        case "mp3": return mp3(url)
        default: return ParsedTags()
        }
    }

    private static func wavPack(_ url: URL) -> ParsedTags {
        guard let facts = readWavPackFacts(url) else { return ParsedTags() }
        return ParsedTags(
            title: facts.title,
            artist: facts.artist,
            album: facts.album,
            albumArtist: facts.albumArtist,
            composer: facts.composer,
            genre: facts.genre,
            year: facts.year > 0 ? facts.year : nil,
            trackNumber: facts.trackNumber > 0 ? facts.trackNumber : nil,
            duration: facts.duration,
            sampleRate: facts.sampleRate,
            bits: facts.bits
        )
    }

    private static func flac(_ url: URL) -> ParsedTags {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ParsedTags() }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic == Data("fLaC".utf8) else { return ParsedTags() }
        var tags = ParsedTags()
        for _ in 0..<64 {
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else { break }
            let last = header[0] & 0x80 != 0
            let kind = header[0] & 0x7F
            let size = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
            guard size >= 0, size < 8_000_000, let body = try? handle.read(upToCount: size), body.count == size else { break }
            if kind == 0, body.count >= 18 {
                let packed = body.subdata(in: 10..<18).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                let rate = Double((packed >> 44) & 0xFFFFF)
                let bps = Int((packed >> 36) & 0x1F) + 1
                let samples = packed & 0xFFFFFFFFF
                if rate > 0 {
                    tags.sampleRate = rate
                    tags.bits = bps
                    tags.duration = Double(samples) / rate
                }
            } else if kind == 4 {
                applyVorbis(body, to: &tags)
            }
            if last || (kind != 0 && kind != 4 && kind != 6 && tags.sampleRate > 0 && !tags.title.isEmpty) { break }
        }
        return tags
    }

    private static func applyVorbis(_ body: Data, to tags: inout ParsedTags) {
        var cursor = 0
        guard let vendor = le32(body, &cursor) else { return }
        cursor += vendor
        guard let count = le32(body, &cursor) else { return }
        for _ in 0..<min(count, 64) {
            guard let length = le32(body, &cursor), cursor + length <= body.count else { return }
            let text = String(data: body.subdata(in: cursor..<(cursor + length)), encoding: .utf8) ?? ""
            cursor += length
            guard let split = text.firstIndex(of: "=") else { continue }
            let key = text[..<split].uppercased()
            let value = text[text.index(after: split)...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            switch key {
            case "TITLE": tags.title = value
            case "ARTIST": tags.artist = value
            case "ALBUM": tags.album = value
            case "ALBUMARTIST", "ALBUM ARTIST": tags.albumArtist = value
            case "COMPOSER": tags.composer = value
            case "GENRE": tags.genre = value
            case "DATE", "YEAR": tags.year = year(in: value)
            case "TRACKNUMBER", "TRACK": tags.trackNumber = number(in: value)
            default: break
            }
        }
    }

    private static func dsf(_ url: URL) -> ParsedTags {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ParsedTags() }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 92), header.count >= 92, header.prefix(4) == Data("DSD ".utf8) else {
            return ParsedTags()
        }
        var tags = ParsedTags()
        let rate = Double(leInt(header, 56, 4))
        let samples = Double(leInt(header, 64, 8))
        if rate > 0 {
            tags.sampleRate = rate
            tags.bits = 1
            tags.duration = samples / rate
        }
        let id3At = leInt(header, 20, 8)
        if id3At > 28 {
            try? handle.seek(toOffset: UInt64(id3At))
            if let blob = try? handle.read(upToCount: 2_000_000) {
                applyID3(blob, to: &tags)
            }
        }
        return tags
    }

    private static func dff(_ url: URL) -> ParsedTags {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ParsedTags() }
        defer { try? handle.close() }
        guard let form = try? handle.read(upToCount: 16), form.count == 16,
              form.prefix(4) == Data("FRM8".utf8) else { return ParsedTags() }
        var tags = ParsedTags()
        var channels = 2
        for _ in 0..<32 {
            guard let chunk = try? handle.read(upToCount: 12), chunk.count == 12 else { break }
            let id = ascii(chunk, 0, 4)
            let size = beInt(chunk, 4, 8)
            // beInt wraps silently on a malformed size (high bit set); a
            // negative size would trap the UInt64 conversion in the skip
            // branch below.
            guard size >= 0 else { break }
            let start = handle.offsetInFile
            if id == "PROP", size > 0, size < 1_000_000, let body = try? handle.read(upToCount: Int(size)) {
                var cursor = 4
                while cursor + 12 <= body.count {
                    let child = ascii(body, cursor, 4)
                    let childSize = beInt(body, cursor + 4, 8)
                    // beInt wraps on a malformed size; a negative childSize
                    // would drive `cursor` backwards into the negative-offset
                    // reads below, so stop parsing the chunk instead.
                    guard childSize >= 0 else { break }
                    if child == "FS  ", cursor + 16 <= body.count {
                        tags.sampleRate = Double(beInt(body, cursor + 12, 4))
                        tags.bits = 1
                    } else if child == "CHNL", cursor + 14 <= body.count {
                        channels = max(1, beInt(body, cursor + 12, 2))
                    }
                    let step = 12 + Int(childSize) + (childSize % 2 == 1 ? 1 : 0)
                    cursor += step
                }
            } else if id == "DIIN", size > 0, size < 4_000_000, let body = try? handle.read(upToCount: Int(size)) {
                applyDFFInfo(body, to: &tags)
            } else if id == "DSD " {
                if tags.sampleRate > 0 {
                    tags.duration = Double(size) / (Double(channels) * tags.sampleRate / 8)
                }
                break
            } else if id == "ID3 ", size > 0, size < 4_000_000, let body = try? handle.read(upToCount: Int(size)) {
                applyID3(body, to: &tags)
            } else {
                let pad = size % 2 == 1 ? 1 : 0
                try? handle.seek(toOffset: start + UInt64(size) + UInt64(pad))
            }
        }
        return tags
    }

    private static func applyDFFInfo(_ body: Data, to tags: inout ParsedTags) {
        var cursor = 0
        while cursor + 12 <= body.count {
            let id = ascii(body, cursor, 4)
            let size = beInt(body, cursor + 4, 8)
            let start = cursor + 12
            // A wrapped (negative) size would push `cursor` backwards and the
            // next iteration would read at a negative offset.
            guard size >= 0, size < 1_000_000, start + Int(size) <= body.count else { return }
            let text = countedText(body, start, Int(size))
            switch id {
            case "DITI": tags.title = text
            case "DIAR": tags.artist = text
            case "ID3 ": applyID3(body.subdata(in: start..<(start + Int(size))), to: &tags)
            default: break
            }
            cursor = start + Int(size) + (size % 2 == 1 ? 1 : 0)
        }
    }

    private static func wav(_ url: URL) -> ParsedTags {
        riff(url, form: "WAVE")
    }

    private static func aiff(_ url: URL) -> ParsedTags {
        riff(url, form: "AIFF")
    }

    private static func riff(_ url: URL, form expected: String) -> ParsedTags {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ParsedTags() }
        defer { try? handle.close() }
        guard let form = try? handle.read(upToCount: 12), form.count == 12,
              ascii(form, 0, 4) == "FORM" || ascii(form, 0, 4) == "RIFF" else { return ParsedTags() }
        let kind = ascii(form, 8, 4)
        guard kind == expected || (expected == "AIFF" && kind == "AIFC") else { return ParsedTags() }
        let big = expected == "AIFF"
        var tags = ParsedTags()
        var frameBytes = 0
        for _ in 0..<64 {
            guard let header = try? handle.read(upToCount: 8), header.count == 8 else { break }
            let id = ascii(header, 0, 4)
            let size = big ? beInt(header, 4, 4) : leInt(header, 4, 4)
            let start = handle.offsetInFile
            if size < 0 || size > 20_000_000 {
                break
            }
            if id == "fmt " || id == "COMM" || id == "LIST" || id == "INFO" || id == "id3 " || id == "ID3 " || id == "NAME" || id == "AUTH" {
                if let body = try? handle.read(upToCount: Int(size)), body.count == Int(size) {
                    if id == "fmt ", body.count >= 16 {
                        let channels = max(1, leInt(body, 2, 2))
                        tags.sampleRate = Double(leInt(body, 4, 4))
                        tags.bits = leInt(body, 14, 2)
                        frameBytes = channels * max(tags.bits, 8) / 8
                    } else if id == "COMM", body.count >= 18 {
                        tags.bits = beInt(body, 6, 2)
                        tags.sampleRate = extended80(body, 8)
                        let frames = Double(beInt(body, 2, 4))
                        if tags.sampleRate > 0 { tags.duration = frames / tags.sampleRate }
                    } else if id == "LIST" || id == "INFO" {
                        applyINFO(body, to: &tags)
                    } else if id == "id3 " || id == "ID3 " {
                        applyID3(body, to: &tags)
                    } else if id == "NAME" {
                        tags.title = latin(body)
                    } else if id == "AUTH" {
                        tags.artist = latin(body)
                    }
                }
            } else if id == "data" || id == "SSND" {
                if tags.sampleRate > 0, tags.duration == 0, id == "data", frameBytes > 0 {
                    tags.duration = Double(size) / Double(frameBytes) / tags.sampleRate
                }
                break
            } else {
                try? handle.seek(toOffset: start + UInt64(size))
            }
            if size % 2 == 1 { try? handle.seek(toOffset: handle.offsetInFile + 1) }
        }
        return tags
    }

    private static func mp3(_ url: URL) -> ParsedTags {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return ParsedTags() }
        defer { try? handle.close() }
        var tags = ParsedTags()
        let fileSize = handle.seekToEndOfFile()
        try? handle.seek(toOffset: 0)

        // ID3v1 tag (last 128 bytes), if present. Read first so its size can
        // be excluded from the MPEG stream estimate below.
        var id3v1Size = 0
        if fileSize >= 128 {
            try? handle.seek(toOffset: fileSize - 128)
            if let tail = try? handle.read(upToCount: 128), tail.count == 128, tail.prefix(3) == Data("TAG".utf8) {
                id3v1Size = 128
                if tags.title.isEmpty { tags.title = latin(tail.subdata(in: 3..<33)) }
                if tags.artist.isEmpty { tags.artist = latin(tail.subdata(in: 33..<63)) }
                if tags.album.isEmpty { tags.album = latin(tail.subdata(in: 63..<93)) }
                if tags.year == nil { tags.year = year(in: latin(tail.subdata(in: 93..<97))) }
                if tail[125] == 0, tail[126] != 0, tags.trackNumber == nil {
                    tags.trackNumber = Int(tail[126])
                }
            }
        }

        // ID3v2 text tags from the head.
        try? handle.seek(toOffset: 0)
        guard let head = try? handle.read(upToCount: 2_000_000), !head.isEmpty else { return tags }
        applyID3(head, to: &tags)

        // MPEG audio: the frame header carries the sample rate, and a Xing/
        // Info header (or, failing that, the stream size over the bitrate)
        // carries the duration. Without this an MP3 shows no duration or
        // sample rate in Details and its duplicate key rounds duration to 0.
        var audioStart = UInt64(0)
        if head.count >= 10, head.prefix(3) == Data("ID3".utf8) {
            audioStart = UInt64(10 + syncsafe(head, 6))
            if (head[5] & 0x10) != 0 { audioStart += 10 } // ID3v2 footer present
        }
        guard audioStart < fileSize else { return tags }
        try? handle.seek(toOffset: min(audioStart, fileSize))
        if let audio = try? handle.read(upToCount: 65_536), !audio.isEmpty {
            let streamBytes = Double(fileSize) - Double(audioStart) - Double(id3v1Size)
            applyMPEGFrames(audio, streamBytes: streamBytes, to: &tags)
        }
        return tags
    }

    /// One parsed MPEG audio frame header.
    private struct MPEGHeader {
        let sampleRate: Double
        let bitrate: Int          // bits per second
        let samplesPerFrame: Int
        let isMPEG1: Bool
        let channelMode: Int      // 3 = mono
    }

    /// Locates the first valid frame header in `audio` and fills in the sample
    /// rate and duration. `streamBytes` is the MPEG stream size (ID3v2/v1
    /// excluded) for the constant-bitrate estimate.
    private static func applyMPEGFrames(_ audio: Data, streamBytes: Double, to tags: inout ParsedTags) {
        var offset = 0
        var header: MPEGHeader?
        while offset + 4 <= audio.count {
            if audio[offset] == 0xFF, (audio[offset + 1] & 0xE0) == 0xE0,
               let parsed = parseMPEGHeader(audio, offset) {
                header = parsed
                break
            }
            offset += 1
        }
        guard let header, header.sampleRate > 0, header.bitrate > 0 else { return }
        tags.sampleRate = header.sampleRate

        // Xing/Info header: exact frame count for VBR (and CBR) streams. The
        // tag sits after the side information; LAME places a CRC (when the
        // frame carries one) after the tag while the standard places it
        // before the side info, so both placements are probed. Flags bit 0
        // marks the frames field, which is the first optional field at +8.
        let sideInfo = header.isMPEG1
            ? (header.channelMode == 3 ? 17 : 32)
            : (header.channelMode == 3 ? 9 : 17)
        for crcAdjust in [0, 2] {
            let xingOffset = offset + 4 + crcAdjust + sideInfo
            guard xingOffset + 12 <= audio.count else { continue }
            let tag = ascii(audio, xingOffset, 4)
            guard tag == "Xing" || tag == "Info" else { continue }
            let flags = beInt(audio, xingOffset + 4, 4)
            if (flags & 0x1) != 0 {
                let frames = beInt(audio, xingOffset + 8, 4)
                if frames > 0 {
                    tags.duration = Double(frames) * Double(header.samplesPerFrame) / header.sampleRate
                    return
                }
            }
            break
        }

        // No Xing: assume constant bitrate and estimate from the stream size.
        // Exact for CBR; an approximation for VBR without a Xing header.
        guard streamBytes > 0 else { return }
        tags.duration = streamBytes * 8 / Double(header.bitrate)
    }

    private static func parseMPEGHeader(_ data: Data, _ offset: Int) -> MPEGHeader? {
        guard offset + 4 <= data.count else { return nil }
        let b1 = Int(data[offset + 1])
        let version = (b1 >> 3) & 0x03        // 0 = MPEG 2.5, 1 = reserved, 2 = MPEG 2, 3 = MPEG 1
        let layerBits = (b1 >> 1) & 0x03      // 0 = reserved, 1 = Layer III, 2 = Layer II, 3 = Layer I
        guard version != 1, layerBits != 0 else { return nil }
        let b2 = Int(data[offset + 2])
        let bitrateIndex = (b2 >> 4) & 0x0F
        let sampleIndex = (b2 >> 2) & 0x03
        let padding = (b2 >> 1) & 0x01
        let b3 = Int(data[offset + 3])
        let channelMode = (b3 >> 6) & 0x03
        guard bitrateIndex > 0, bitrateIndex < 15, sampleIndex < 3 else { return nil }

        let sampleRates: [Double]
        switch version {
        case 3: sampleRates = [44_100, 48_000, 32_000]
        case 2: sampleRates = [22_050, 24_000, 16_000]
        default: sampleRates = [11_025, 12_000, 8_000]  // MPEG 2.5
        }
        let sampleRate = sampleRates[sampleIndex]
        let bitrate = mpegBitrate(version: version, layer: layerBits, index: bitrateIndex)
        guard bitrate > 0 else { return nil }

        let samplesPerFrame: Int
        if layerBits == 3 {
            samplesPerFrame = 384  // Layer I
        } else {
            samplesPerFrame = version == 3 ? 1_152 : 576  // Layer II / III
        }

        let rate = Double(bitrate)
        let frameLength: Int
        if layerBits == 3 {
            frameLength = (Int(12 * rate / sampleRate) + padding) * 4
        } else {
            let multiplier = version == 3 ? 144 : 72
            frameLength = Int(Double(multiplier) * rate / sampleRate) + padding
        }
        // A sane frame length rejects false syncs that happen to carry
        // in-range bitrate/sample indices.
        guard frameLength >= 4, frameLength < 8_192 else { return nil }

        return MPEGHeader(
            sampleRate: sampleRate,
            bitrate: bitrate,
            samplesPerFrame: samplesPerFrame,
            isMPEG1: version == 3,
            channelMode: channelMode
        )
    }

    /// Bitrate table lookup in bits per second. Index 0 is "free" and 15 is
    /// "bad"; both are rejected by the caller.
    private static func mpegBitrate(version: Int, layer: Int, index: Int) -> Int {
        let kbps: Int
        switch (version, layer) {
        case (3, 3):  // MPEG 1, Layer I
            let t = [0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448, 0]; kbps = t[index]
        case (3, 2):  // MPEG 1, Layer II
            let t = [0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 0]; kbps = t[index]
        case (3, 1):  // MPEG 1, Layer III
            let t = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0]; kbps = t[index]
        case (2, 3), (0, 3):  // MPEG 2 / 2.5, Layer I
            let t = [0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256, 0]; kbps = t[index]
        case (2, 2), (0, 2):  // MPEG 2 / 2.5, Layer II
            let t = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0]; kbps = t[index]
        case (2, 1), (0, 1):  // MPEG 2 / 2.5, Layer III
            let t = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0]; kbps = t[index]
        default:
            return 0
        }
        return kbps * 1_000
    }

    private static func applyINFO(_ body: Data, to tags: inout ParsedTags) {
        var cursor = ascii(body, 0, 4) == "INFO" ? 4 : 0
        while cursor + 8 <= body.count {
            let id = ascii(body, cursor, 4)
            let size = leInt(body, cursor + 4, 4)
            let start = cursor + 8
            guard size >= 0, start + size <= body.count else { return }
            let value = latin(body.subdata(in: start..<(start + size)))
            switch id {
            case "INAM": tags.title = value
            case "IART": tags.artist = value
            case "IPRD": tags.album = value
            case "IGNR": tags.genre = value
            case "ICRD": tags.year = year(in: value)
            case "ITRK": tags.trackNumber = number(in: value)
            case "ICMT": if tags.composer.isEmpty { tags.composer = "" }
            default: break
            }
            cursor = start + size + (size % 2 == 1 ? 1 : 0)
        }
    }

    private static func applyID3(_ data: Data, to tags: inout ParsedTags) {
        guard data.count > 10, data.prefix(3) == Data("ID3".utf8) else { return }
        let version = data[3]
        let tagSize = syncsafe(data, 6)
        let end = min(data.count, 10 + tagSize)
        var index = 10
        while index + 10 <= end {
            let id = ascii(data, index, 4)
            if id.isEmpty || id.first == "\0" { break }
            let frameSize = version >= 4 ? syncsafe(data, index + 4) : beInt(data, index + 4, 4)
            index += 10
            guard frameSize > 0, index + frameSize <= end else { break }
            let frame = data.subdata(in: index..<(index + frameSize))
            let value = id3Text(frame)
            switch id {
            case "TIT2": tags.title = value
            case "TPE1": tags.artist = value
            case "TPE2": tags.albumArtist = value
            case "TALB": tags.album = value
            case "TCOM": tags.composer = value
            case "TCON": tags.genre = genre(value)
            case "TYER", "TDRC": tags.year = year(in: value)
            case "TRCK": tags.trackNumber = number(in: value)
            default: break
            }
            index += frameSize
        }
    }

    private static func id3Text(_ frame: Data) -> String {
        guard let encoding = frame.first else { return "" }
        let body = frame.dropFirst()
        let text: String
        switch encoding {
        case 0: text = String(data: body, encoding: .isoLatin1) ?? ""
        case 1: text = String(data: body, encoding: .utf16) ?? ""
        case 2: text = String(data: body, encoding: .utf16BigEndian) ?? ""
        default: text = String(data: body, encoding: .utf8) ?? ""
        }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: "\0 ").union(.whitespacesAndNewlines))
    }

    private static func countedText(_ data: Data, _ offset: Int, _ limit: Int) -> String {
        guard offset >= 0, offset + 4 <= data.count else { return "" }
        let count = min(beInt(data, offset, 4), limit - 4, data.count - offset - 4)
        guard count > 0 else { return "" }
        return latin(data.subdata(in: (offset + 4)..<(offset + 4 + count)))
    }

    private static func latin(_ data: Data) -> String {
        let trimmed = data.prefix { $0 != 0 }
        return (String(data: trimmed, encoding: .utf8) ?? String(data: trimmed, encoding: .isoLatin1) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func genre(_ text: String) -> String {
        guard text.hasPrefix("("), let end = text.firstIndex(of: ")") else { return text }
        let rest = text[text.index(after: end)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? text : rest
    }

    private static func year(in text: String) -> Int? {
        guard let match = text.range(of: #"\b(?:19|20)\d{2}\b"#, options: .regularExpression) else { return nil }
        return Int(text[match])
    }

    private static func number(in text: String) -> Int? {
        let digits = text.prefix { $0.isNumber }
        guard !digits.isEmpty else { return nil }
        return Int(digits)
    }

    private static func le32(_ data: Data, _ cursor: inout Int) -> Int? {
        guard cursor + 4 <= data.count else { return nil }
        let value = leInt(data, cursor, 4)
        cursor += 4
        return value
    }

    private static func leInt(_ data: Data, _ offset: Int, _ count: Int) -> Int {
        guard offset >= 0 else { return 0 }
        var value = 0
        for index in 0..<count where offset + index < data.count {
            value |= Int(data[offset + index]) << (8 * index)
        }
        return value
    }

    private static func beInt(_ data: Data, _ offset: Int, _ count: Int) -> Int {
        guard offset >= 0 else { return 0 }
        var value = 0
        for index in 0..<count where offset + index < data.count {
            value = (value << 8) | Int(data[offset + index])
        }
        return value
    }

    private static func syncsafe(_ data: Data, _ offset: Int) -> Int {
        guard offset + 4 <= data.count else { return 0 }
        return (Int(data[offset]) & 0x7F) << 21
            | (Int(data[offset + 1]) & 0x7F) << 14
            | (Int(data[offset + 2]) & 0x7F) << 7
            | (Int(data[offset + 3]) & 0x7F)
    }

    private static func ascii(_ data: Data, _ offset: Int, _ count: Int) -> String {
        guard offset >= 0, count >= 0, offset + count <= data.count else { return "" }
        return String(data: data.subdata(in: offset..<(offset + count)), encoding: .ascii) ?? ""
    }

    private static func extended80(_ data: Data, _ offset: Int) -> Double {
        guard offset + 10 <= data.count else { return 0 }
        let exponent = (Int(data[offset]) << 8 | Int(data[offset + 1])) & 0x7FFF
        var mantissa: UInt64 = 0
        for index in 0..<8 {
            mantissa = (mantissa << 8) | UInt64(data[offset + 2 + index])
        }
        guard mantissa > 0, exponent > 0 else { return 0 }
        let shift = exponent - 16383 - 63
        if shift >= 0 { return Double(mantissa) * pow(2, Double(shift)) }
        return Double(mantissa) / pow(2, Double(-shift))
    }
}
