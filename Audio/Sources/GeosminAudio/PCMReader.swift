import Foundation

protocol PCMReader: AnyObject {
    var sampleRate: Double { get }
    var duration: Double { get }
    var position: Double { get }
    /// Decoder failures since this reader was opened. A zero return from
    /// `read` is clean EOF only when this count is zero.
    var readErrorCount: Int64 { get }
    func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) -> Int
    func seek(to seconds: Double) -> Bool
}

extension PCMReader {
    var readErrorCount: Int64 { 0 }
}

struct TrackFacts: Sendable, Equatable {
    let kind: String
    let detail: String
    let fileRate: Double
    let pcmRate: Double
    let duration: Double
    let dsdRate: Int?
}

func formatHz(_ rate: Double) -> String {
    guard rate > 0 else { return "—" }
    let khz = rate / 1000
    if abs(khz - khz.rounded()) < 0.05 {
        return "\(Int(khz.rounded())) kHz"
    }
    return String(format: "%.1f kHz", khz)
}
