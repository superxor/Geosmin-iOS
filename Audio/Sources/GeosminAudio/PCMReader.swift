import Foundation

protocol PCMReader: AnyObject {
    var sampleRate: Double { get }
    var duration: Double { get }
    var position: Double { get }
    func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) -> Int
    func seek(to seconds: Double) -> Bool
}

struct TrackFacts: Sendable, Equatable {
    let kind: String
    let detail: String
    let fileRate: Double
    let pcmRate: Double
    let duration: Double
    let dsdRate: Int?
    var wantsDoP: Bool { dopCarrier(dsdRate: dsdRate ?? 0) != nil }
}

func formatHz(_ rate: Double) -> String {
    guard rate > 0 else { return "—" }
    let khz = rate / 1000
    if abs(khz - khz.rounded()) < 0.05 {
        return "\(Int(khz.rounded())) kHz"
    }
    return String(format: "%.1f kHz", khz)
}
