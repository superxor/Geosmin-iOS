import CSACD
import Foundation

public struct SACDTrack: Sendable, Equatable, Identifiable {
    public var id: Int { number }
    public let number: Int
    public let title: String
    public let performer: String
    public let duration: Double
}

public struct SACDDisc: Sendable, Equatable {
    public let albumTitle: String
    public let albumArtist: String
    public let isDST: Bool
    public let sampleRate: Int
    public let tracks: [SACDTrack]
}

public enum SACDCatalog {
    public static func isSACD(_ url: URL) -> Bool {
        url.path.withCString { csacd_is_sacd_iso($0) == 1 }
    }

    public static func probe(_ url: URL) -> SACDDisc? {
        let rawPtr = UnsafeMutablePointer<csacd_disc_info_t>.allocate(capacity: 1)
        defer { rawPtr.deallocate() }
        let status = url.path.withCString { csacd_probe_iso($0, rawPtr) }
        guard status == 0, rawPtr.pointee.track_count > 0 else { return nil }
        let count = Int(rawPtr.pointee.track_count)
        let tracksPtr = UnsafeRawPointer(rawPtr.pointer(to: \.tracks)!)
            .assumingMemoryBound(to: csacd_track_info_t.self)
        var tracks: [SACDTrack] = []
        tracks.reserveCapacity(count)
        for i in 0..<count {
            let info = tracksPtr.advanced(by: i)
            tracks.append(SACDTrack(
                number: Int(info.pointee.track_number),
                title: cString(info.pointer(to: \.title)!),
                performer: cString(info.pointer(to: \.performer)!),
                duration: info.pointee.duration_seconds
            ))
        }
        return SACDDisc(
            albumTitle: cString(rawPtr.pointer(to: \.album_title)!),
            albumArtist: cString(rawPtr.pointer(to: \.album_artist)!),
            isDST: rawPtr.pointee.is_dst != 0,
            sampleRate: Int(rawPtr.pointee.sample_rate),
            tracks: tracks
        )
    }

    private static func cString<T>(_ ptr: UnsafePointer<T>) -> String {
        ptr.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
    }
}

final class SACDBytes: DSDByteSource {
    let dsdRate: Int
    let duration: Double
    var position: Double { csacd_get_position(reader) }
    private(set) var readErrorCount: Int64 = 0
    private let reader: OpaquePointer
    private let fileURL: URL

    init(url: URL, trackNumber: Int) throws {
        var err = [CChar](repeating: 0, count: 256)
        guard let handle = url.path.withCString({ csacd_open_track($0, Int32(trackNumber), &err, err.count) }) else {
            let msg = String(cString: err)
            throw AudioFailure(message: msg.isEmpty ? "Couldn't open SACD ISO track \(trackNumber)" : msg)
        }
        reader = handle
        fileURL = url
        dsdRate = 2_822_400
        duration = csacd_get_duration(handle)
    }

    deinit { csacd_close(reader) }

    func readBytes(left: UnsafeMutablePointer<UInt8>, right: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let got = Int(csacd_read_dsd(reader, left, right, Int32(count)))
        // csacd_read_dsd returns 0 at track EOF and < 0 on error (csacd.h).
        // Keep the graceful EOF behavior but make a genuine read error
        // visible instead of silently ending the track.
        if got < 0 {
            readErrorCount += 1
            fputs("SACD ISO read error (\(got)) in \(fileURL.lastPathComponent) - treating as end of track\n", stderr)
            return 0
        }
        return got
    }

    func seek(to seconds: Double) -> Bool {
        csacd_seek(reader, seconds) == 0
    }
}
