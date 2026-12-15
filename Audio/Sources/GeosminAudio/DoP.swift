import Foundation

func packDoP(source: DSDByteSource, into: UnsafeMutablePointer<Int32>, frames: Int, phase: inout Int) -> Int {
    guard frames > 0 else { return 0 }
    let left = UnsafeMutablePointer<UInt8>.allocate(capacity: frames * 2)
    let right = UnsafeMutablePointer<UInt8>.allocate(capacity: frames * 2)
    defer {
        left.deallocate()
        right.deallocate()
    }
    let gotBytes = source.readBytes(left: left, right: right, count: frames * 2)
    let whole = gotBytes - (gotBytes % 2)
    let count = whole / 2
    for i in 0..<count {
        let marker: UInt32 = (phase & 1) == 0 ? 0x05 : 0xFA
        phase += 1
        let wordL = ((marker << 16) | (UInt32(left[i * 2]) << 8) | UInt32(left[i * 2 + 1])) << 8
        let wordR = ((marker << 16) | (UInt32(right[i * 2]) << 8) | UInt32(right[i * 2 + 1])) << 8
        into[i * 2] = Int32(bitPattern: wordL)
        into[i * 2 + 1] = Int32(bitPattern: wordR)
    }
    return count
}

struct OutputRequest {
    let rate: Double
    let wantsDoP: Bool
}

func outputRequest(facts: TrackFacts, negotiates: Bool, allowsDoP: Bool) -> OutputRequest {
    guard negotiates else { return OutputRequest(rate: 48_000, wantsDoP: false) }
    if allowsDoP, let dsd = facts.dsdRate, let carrier = dopCarrier(dsdRate: dsd) {
        return OutputRequest(rate: carrier, wantsDoP: true)
    }
    let rate = facts.pcmRate > 0 ? min(facts.pcmRate, 768_000) : 48_000
    return OutputRequest(rate: rate, wantsDoP: false)
}

func rateMatches(_ requested: Double, _ actual: Double) -> Bool {
    guard requested > 0, actual > 0 else { return false }
    return abs(actual - requested) / requested < 0.02
}
