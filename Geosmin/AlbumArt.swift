import AVFoundation
import CryptoKit
import Foundation
import UIKit

enum AlbumArt {
    private static let sidecarNames = ["cover", "folder", "album", "artwork", "front"]
    private static let imageExtensions = ["jpg", "jpeg", "png"]

    static func key(album: String, artist: String, file: URL) -> String {
        let albumName = album.trimmingCharacters(in: .whitespacesAndNewlines)
        let artistName = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if albumName.isEmpty {
            return "file:\(file.lastPathComponent.lowercased())"
        }
        return "\(artistName.lowercased())\u{1f}\(albumName.lowercased())"
    }

    static func isImageFile(_ url: URL) -> Bool {
        imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// Fast disk-only lookup so cached covers appear immediately on launch without reading audio files or the network.
    static func cached(key: String, album: String, artist: String) -> Data? {
        if let url = cacheURL(forKey: key),
           let data = try? Data(contentsOf: url),
           isImage(data) {
            return data
        }
        if let legacy = legacyCacheURL(album: album, artist: artist),
           let data = try? Data(contentsOf: legacy),
           isImage(data) {
            store(data, forKey: key)
            return data
        }
        return nil
    }

    static func resolve(key: String, files: [URL], album: String, artist: String, allowSharedCover: Bool) async -> Data? {
        if let hit = cached(key: key, album: album, artist: artist) { return hit }
        var found: Data?
        for file in files {
            if let embedded = await embeddedPicture(file) {
                found = embedded
                break
            }
            if let sidecar = namedSidecar(for: file) {
                found = sidecar
                break
            }
        }
        if found == nil, allowSharedCover {
            found = sharedCover(near: files)
        }
        if found == nil {
            found = await download(album: album, artist: artist)
        }
        guard let found else { return nil }
        return store(found, forKey: key)
    }

    static func remember(_ data: Data, album: String, artist: String) {
        guard isImage(data) else { return }
        let k = "\(artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())\u{1f}\(album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        _ = store(data, forKey: k)
        if let legacy = legacyCacheURL(album: album, artist: artist) {
            try? FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: legacy, options: .atomic)
        }
    }

    @discardableResult
    private static func store(_ data: Data, forKey key: String) -> Data {
        let compact = downscale(data, maxSide: 512) ?? data
        if let url = cacheURL(forKey: key) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? compact.write(to: url, options: .atomic)
        }
        return compact
    }

    private static func downscale(_ data: Data, maxSide: CGFloat) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let size = image.size
        let longest = max(size.width, size.height)
        if longest <= maxSide, data.count <= 180_000 {
            return data
        }
        let scale = longest > maxSide ? maxSide / longest : 1
        let target = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return rendered.jpegData(compressionQuality: 0.82)
    }

    static func siblingCover(nextTo file: URL) -> Data? {
        let folder = file.deletingLastPathComponent()
        for name in sidecarNames {
            for ext in imageExtensions {
                let url = folder.appendingPathComponent("\(name).\(ext)")
                if let data = try? Data(contentsOf: url), isImage(data) { return data }
            }
        }
        return nil
    }

    private static func embeddedPicture(_ url: URL) async -> Data? {
        switch url.pathExtension.lowercased() {
        case "dsf":
            return id3Picture(atEndOfDSF: url)
        case "flac":
            return flacPicture(url)
        case "mp3", "wav", "aif", "aiff":
            return id3Picture(atStart: url)
        case "m4a", "alac", "aac", "caf":
            return await assetPictureTimed(url)
        default:
            return nil
        }
    }

    private static func assetPictureTimed(_ url: URL) async -> Data? {
        await withTaskGroup(of: Data?.self) { group in
            group.addTask { await assetPicture(url) }
            group.addTask {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
    }

    private static func assetPicture(_ url: URL) async -> Data? {
        let asset = AVURLAsset(url: url)
        if let common = try? await asset.load(.commonMetadata),
           let item = common.first(where: { $0.commonKey == .commonKeyArtwork }),
           let data = try? await item.load(.dataValue),
           isImage(data) {
            return data
        }
        guard let formats = try? await asset.load(.availableMetadataFormats) else { return nil }
        for format in formats {
            guard let items = try? await asset.loadMetadata(for: format) else { continue }
            for item in items {
                let identifier = item.identifier
                let isPicture = item.commonKey == .commonKeyArtwork
                    || identifier == .id3MetadataAttachedPicture
                    || identifier == .iTunesMetadataCoverArt
                guard isPicture, let data = try? await item.load(.dataValue), isImage(data) else { continue }
                return data
            }
        }
        return nil
    }

    private static func namedSidecar(for file: URL) -> Data? {
        let stem = file.deletingPathExtension().lastPathComponent
        let folder = file.deletingLastPathComponent()
        for ext in imageExtensions {
            let url = folder.appendingPathComponent("\(stem).\(ext)")
            if let data = try? Data(contentsOf: url), isImage(data) { return data }
        }
        return nil
    }

    private static func sharedCover(near files: [URL]) -> Data? {
        guard let folder = files.first?.deletingLastPathComponent() else { return nil }
        let ours = Set(files.map(\.path))
        let audioExtensions: Set<String> = ["flac", "dsf", "dff", "wv", "iso", "m4a", "mp3", "wav", "aif", "aiff", "aac", "caf", "alac"]
        let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let otherAudio = contents.contains { url in
            audioExtensions.contains(url.pathExtension.lowercased()) && !ours.contains(url.path)
        }
        guard !otherAudio else { return nil }
        for name in sidecarNames {
            for ext in imageExtensions {
                let url = folder.appendingPathComponent("\(name).\(ext)")
                if let data = try? Data(contentsOf: url), isImage(data) { return data }
            }
        }
        return nil
    }

    private static func download(album: String, artist: String) async -> Data? {
        let albumName = album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !albumName.isEmpty, albumName.caseInsensitiveCompare("Unknown Album") != .orderedSame else { return nil }
        guard let mbid = await musicBrainzRelease(album: albumName, artist: artist) else { return nil }
        guard let data = await coverArt(release: mbid), isImage(data) else { return nil }
        return data
    }

    private static func musicBrainzRelease(album: String, artist: String) async -> String? {
        let artistName = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let query = artistName.isEmpty
            ? "release:\"\(lucene(album))\""
            : "release:\"\(lucene(album))\" AND artist:\"\(lucene(artistName))\""
        guard var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/") else { return nil }
        components.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "1"),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Geosmin iOS (local.geosmin.ios)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let releases = json["releases"] as? [[String: Any]],
              let id = releases.first?["id"] as? String,
              !id.isEmpty else { return nil }
        return id
    }

    private static func coverArt(release id: String) async -> Data? {
        guard let url = URL(string: "https://coverartarchive.org/release/\(id)/front-500") else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Geosmin iOS (local.geosmin.ios)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
        return data
    }

    private static func cacheURL(forKey key: String) -> URL? {
        guard !key.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Artwork", isDirectory: true)
        return folder.appendingPathComponent(digest).appendingPathExtension("jpg")
    }

    private static func legacyCacheURL(album: String, artist: String) -> URL? {
        let albumName = album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !albumName.isEmpty else { return nil }
        let raw = "\(artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|\(albumName.lowercased())"
        let digest = SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Artwork", isDirectory: true)
        return folder.appendingPathComponent(digest).appendingPathExtension("img")
    }

    private static func lucene(_ text: String) -> String {
        text.replacingOccurrences(of: "\"", with: "")
    }

    private static func isImage(_ data: Data) -> Bool {
        data.starts(with: [0xFF, 0xD8, 0xFF]) || data.starts(with: [0x89, 0x50, 0x4E, 0x47])
    }

    private static func id3Picture(atEndOfDSF url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 28), header.count == 28,
              header.prefix(4) == Data("DSD ".utf8) else { return nil }
        let offset = header.subdata(in: 20..<28).withUnsafeBytes { raw in
            UInt64(littleEndian: raw.loadUnaligned(as: UInt64.self))
        }
        guard offset > 28 else { return nil }
        try? handle.seek(toOffset: offset)
        guard let blob = try? handle.read(upToCount: 12_000_000) else { return nil }
        return id3Picture(blob)
    }

    private static func id3Picture(atStart url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let blob = try? handle.read(upToCount: 12_000_000) else { return nil }
        try? handle.close()
        return id3Picture(blob)
    }

    private static func id3Picture(_ data: Data) -> Data? {
        guard data.count > 10, data.prefix(3) == Data("ID3".utf8) else { return nil }
        let version = data[3]
        let tagSize = syncsafe(data, 6)
        let end = min(data.count, 10 + tagSize)
        var index = 10
        var fallback: Data?
        while index + 10 <= end {
            let id = String(bytes: data[index..<(index + 4)], encoding: .ascii) ?? ""
            if id.isEmpty || id.first == "\0" { break }
            let frameSize = version >= 4
                ? syncsafe(data, index + 4)
                : (Int(data[index + 4]) << 24) | (Int(data[index + 5]) << 16) | (Int(data[index + 6]) << 8) | Int(data[index + 7])
            index += 10
            guard frameSize > 0, index + frameSize <= end else { break }
            if id == "APIC" {
                let frame = data.subdata(in: index..<(index + frameSize))
                if let image = apicImage(frame) {
                    let type = frame.count > 1 ? pictureType(frame) : 0
                    if type == 3 { return image }
                    if fallback == nil { fallback = image }
                }
            }
            index += frameSize
        }
        return fallback
    }

    private static func pictureType(_ frame: Data) -> UInt8 {
        var index = 1
        while index < frame.count, frame[index] != 0 { index += 1 }
        index += 1
        guard index < frame.count else { return 0 }
        return frame[index]
    }

    private static func apicImage(_ frame: Data) -> Data? {
        guard frame.count > 4 else { return nil }
        let encoding = frame[0]
        var index = 1
        while index < frame.count, frame[index] != 0 { index += 1 }
        index += 1
        guard index < frame.count else { return nil }
        index += 1
        if encoding == 1 || encoding == 2 {
            while index + 1 < frame.count, !(frame[index] == 0 && frame[index + 1] == 0) { index += 1 }
            index += 2
        } else {
            while index < frame.count, frame[index] != 0 { index += 1 }
            index += 1
        }
        guard index < frame.count else { return nil }
        let image = frame.subdata(in: index..<frame.count)
        if isImage(image) { return image }
        if let jpeg = image.range(of: Data([0xFF, 0xD8, 0xFF])) {
            return image.subdata(in: jpeg.lowerBound..<image.count)
        }
        return nil
    }

    private static func syncsafe(_ data: Data, _ offset: Int) -> Int {
        guard offset + 4 <= data.count else { return 0 }
        return (Int(data[offset]) & 0x7F) << 21
            | (Int(data[offset + 1]) & 0x7F) << 14
            | (Int(data[offset + 2]) & 0x7F) << 7
            | (Int(data[offset + 3]) & 0x7F)
    }

    private static func flacPicture(_ url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic == Data("fLaC".utf8) else { return nil }
        var fallback: Data?
        while true {
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else { return fallback }
            let last = (header[0] & 0x80) != 0
            let type = header[0] & 0x7F
            let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
            guard length > 0, length < 20_000_000 else { return fallback }
            if type == 6, let block = try? handle.read(upToCount: length), block.count == length {
                if let image = flacPictureData(block) {
                    let pictureType = block.count >= 4
                        ? (Int(block[0]) << 24) | (Int(block[1]) << 16) | (Int(block[2]) << 8) | Int(block[3])
                        : 0
                    if pictureType == 3 { return image }
                    if fallback == nil { fallback = image }
                }
            } else {
                let next = handle.offsetInFile + UInt64(length)
                try? handle.seek(toOffset: next)
            }
            if last { break }
        }
        return fallback
    }

    private static func flacPictureData(_ block: Data) -> Data? {
        func u32(_ offset: Int) -> Int? {
            guard offset + 4 <= block.count else { return nil }
            return (Int(block[offset]) << 24) | (Int(block[offset + 1]) << 16) | (Int(block[offset + 2]) << 8) | Int(block[offset + 3])
        }
        guard let mimeLength = u32(4) else { return nil }
        var offset = 8 + mimeLength
        guard let descriptionLength = u32(offset) else { return nil }
        offset += 4 + descriptionLength + 16
        guard let dataLength = u32(offset), offset + 4 + dataLength <= block.count else { return nil }
        let image = block.subdata(in: (offset + 4)..<(offset + 4 + dataLength))
        return isImage(image) ? image : nil
    }
}
