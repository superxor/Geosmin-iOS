import AVFoundation
import Foundation

enum CueLibrary {
    static func tracks(in cueURL: URL) async -> [QueueItem] {
        guard let sheet = parse(cueURL) else { return [] }
        let folder = cueURL.deletingLastPathComponent()
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        var groups: [(url: URL, tracks: [CueTrack])] = []
        var cache: [String: URL] = [:]
        for track in sheet.tracks {
            guard let backing = cache[track.file] ?? resolve(track.file, in: folder, entries: entries) else {
                return []
            }
            cache[track.file] = backing
            if let last = groups.indices.last, groups[last].url == backing {
                groups[last].tracks.append(track)
            } else {
                groups.append((backing, [track]))
            }
        }

        var durations: [String: Double] = [:]
        for url in Set(groups.map(\.url)) {
            durations[url.path] = await mediaDuration(url)
        }

        let year = year(from: sheet.date)
        var items: [QueueItem] = []
        for group in groups {
            let fileDuration = durations[group.url.path] ?? 0
            let bytes = fileSize(group.url)
            for index in group.tracks.indices {
                let track = group.tracks[index]
                let start = max(0, track.start)
                let end: Double?
                if index + 1 < group.tracks.count {
                    end = max(start, group.tracks[index + 1].start)
                } else if fileDuration > start {
                    end = fileDuration
                } else {
                    end = nil
                }
                let duration = end.map { max(0, $0 - start) } ?? 0
                let title = track.title.isEmpty ? String(format: "Track %02d", track.number) : track.title
                let artist = track.performer.isEmpty ? sheet.performer : track.performer
                items.append(QueueItem(
                    url: group.url,
                    sacdTrack: nil,
                    title: title,
                    artist: artist,
                    album: sheet.title.isEmpty ? group.url.deletingPathExtension().lastPathComponent : sheet.title,
                    albumArtist: sheet.performer,
                    composer: track.songwriter.isEmpty ? sheet.songwriter : track.songwriter,
                    genre: sheet.genre,
                    year: year,
                    trackNumber: track.number,
                    duration: duration,
                    byteCount: bytes,
                    cueStart: start,
                    cueEnd: end,
                    cueURL: cueURL
                ))
            }
        }
        return items
    }

    static func copySiblings(of sourceCue: URL, into folder: URL) {
        guard let sheet = parse(sourceCue) else { return }
        let sourceFolder = sourceCue.deletingLastPathComponent()
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: sourceFolder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []
        for track in sheet.tracks {
            guard let backing = resolve(track.file, in: sourceFolder, entries: entries) else { continue }
            let dest = folder.appendingPathComponent(backing.lastPathComponent)
            guard !FileManager.default.fileExists(atPath: dest.path) else { continue }
            try? FileManager.default.copyItem(at: backing, to: dest)
        }
    }

    private struct CueTrack {
        var number: Int
        var title: String
        var performer: String
        var songwriter: String
        var file: String
        var start: Double
    }

    private struct Sheet {
        var title = ""
        var performer = ""
        var songwriter = ""
        var genre = ""
        var date = ""
        var tracks: [CueTrack] = []
    }

    private static func parse(_ url: URL) -> Sheet? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        let text = decode(data)
        guard !text.isEmpty else { return nil }

        var sheet = Sheet()
        var file = ""
        var inTrack = false
        var audio = false
        var number = 0
        var title = ""
        var performer = ""
        var songwriter = ""
        var start: Double?

        func flush() {
            guard inTrack, audio, !file.isEmpty, let start else { return }
            sheet.tracks.append(CueTrack(
                number: number,
                title: title,
                performer: performer,
                songwriter: songwriter,
                file: file,
                start: start
            ))
        }

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let (key, rest) = split(line)
            switch key.uppercased() {
            case "REM":
                let (name, value) = split(rest)
                let clean = unquote(value)
                guard !inTrack, !clean.isEmpty else { continue }
                switch name.uppercased() {
                case "GENRE": sheet.genre = clean
                case "DATE": sheet.date = clean
                default: break
                }
            case "TITLE":
                let value = unquote(rest)
                if inTrack { title = value } else { sheet.title = value }
            case "PERFORMER":
                let value = unquote(rest)
                if inTrack { performer = value } else { sheet.performer = value }
            case "SONGWRITER":
                let value = unquote(rest)
                if inTrack { songwriter = value } else { sheet.songwriter = value }
            case "FILE":
                flush()
                inTrack = false
                audio = false
                file = fileName(from: rest) ?? ""
            case "TRACK":
                flush()
                let (num, mode) = split(rest)
                if let parsed = Int(num), parsed > 0 {
                    inTrack = true
                    audio = mode.uppercased().hasPrefix("AUDIO")
                    number = parsed
                    title = ""
                    performer = ""
                    songwriter = ""
                    start = nil
                } else {
                    inTrack = false
                    audio = false
                }
            case "INDEX":
                guard inTrack, audio else { continue }
                let (index, time) = split(rest)
                guard index == "01" || index == "1", let seconds = cueTime(time) else { continue }
                start = seconds
            default:
                break
            }
        }
        flush()
        return sheet.tracks.isEmpty ? nil : sheet
    }

    private static func decode(_ data: Data) -> String {
        if var utf8 = String(data: data, encoding: .utf8) {
            if utf8.hasPrefix("\u{FEFF}") { utf8.removeFirst() }
            return utf8
        }
        if let latin = String(data: data, encoding: .windowsCP1252) { return latin }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func split(_ text: String) -> (String, String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let space = trimmed.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
            return (trimmed, "")
        }
        return (String(trimmed[..<space]), String(trimmed[space...]).trimmingCharacters(in: .whitespaces))
    }

    private static func unquote(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") else { return trimmed }
        return String(trimmed.dropFirst().dropLast())
    }

    private static func fileName(from rest: String) -> String? {
        let trimmed = rest.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\"") {
            let after = trimmed.index(after: trimmed.startIndex)
            if let close = trimmed[after...].lastIndex(of: "\"") {
                return String(trimmed[after..<close])
            }
        }
        let parts = trimmed.split(separator: " ")
        guard let first = parts.first else { return nil }
        if parts.count >= 2 { return parts.dropLast().joined(separator: " ") }
        return String(first)
    }

    private static func cueTime(_ token: String) -> Double? {
        let parts = token.split(separator: ":")
        guard parts.count == 3,
              let minutes = Int(parts[0]),
              let seconds = Int(parts[1]),
              let frames = Int(parts[2]),
              minutes >= 0, seconds >= 0, seconds < 60, frames >= 0, frames < 75 else { return nil }
        return Double(minutes * 60 + seconds) + Double(frames) / 75.0
    }

    private static func resolve(_ reference: String, in folder: URL, entries: [URL]) -> URL? {
        let base = (reference.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        let direct = folder.appendingPathComponent(base)
        if FileManager.default.isReadableFile(atPath: direct.path) { return direct }
        let lower = base.lowercased()
        if let exact = entries.first(where: { $0.lastPathComponent.lowercased() == lower }),
           FileManager.default.isReadableFile(atPath: exact.path) {
            return exact
        }
        let stem = (base as NSString).deletingPathExtension.lowercased()
        let audio: Set<String> = ["flac", "wav", "aif", "aiff", "wv", "m4a", "mp3", "dsf", "dff", "alac", "caf", "ape"]
        return entries.first {
            $0.deletingPathExtension().lastPathComponent.lowercased() == stem
                && audio.contains($0.pathExtension.lowercased())
                && FileManager.default.isReadableFile(atPath: $0.path)
        }
    }

    private static func mediaDuration(_ url: URL) async -> Double {
        let parsed = FileTags.read(url)
        return parsed.duration > 0 ? parsed.duration : 0
    }

    private static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    private static func year(from text: String) -> Int? {
        guard let match = text.range(of: #"\b(?:19|20)\d{2}\b"#, options: .regularExpression) else { return nil }
        return Int(text[match])
    }
}
