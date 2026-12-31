import Foundation

func loadUnalignedLE<T: FixedWidthInteger>(_ data: Data, _ offset: Int) -> T {
    data.subdata(in: offset..<(offset + MemoryLayout<T>.size)).withUnsafeBytes { raw in
        raw.loadUnaligned(as: T.self)
    }
}

func loadUnalignedBE<T: FixedWidthInteger>(_ data: Data, _ offset: Int) -> T {
    T(bigEndian: loadUnalignedLE(data, offset))
}

let dsdSilenceByte: UInt8 = 0x69

let bitReverse: [UInt8] = {
    (0...255).map { value in
        var input = UInt8(value)
        var reversed: UInt8 = 0
        for _ in 0..<8 {
            reversed = (reversed << 1) | (input & 1)
            input >>= 1
        }
        return reversed
    }
}()

protocol DSDByteSource: AnyObject {
    var dsdRate: Int { get }
    var duration: Double { get }
    var position: Double { get }
    /// Underlying read failures since this source was opened.
    var readErrorCount: Int64 { get }
    func readBytes(left: UnsafeMutablePointer<UInt8>, right: UnsafeMutablePointer<UInt8>, count: Int) -> Int
    func seek(to seconds: Double) -> Bool
}

extension DSDByteSource {
    var readErrorCount: Int64 { 0 }
}

func dsdName(_ rate: Int) -> String {
    switch rate {
    case 2_822_400: return "DSD64"
    case 5_644_800: return "DSD128"
    case 11_289_600: return "DSD256"
    case 22_579_200: return "DSD512"
    default: return "DSD"
    }
}

func dopCarrier(dsdRate: Int) -> Double? {
    switch dsdRate {
    case 2_822_400: return 176_400
    case 5_644_800: return 352_800
    case 11_289_600: return 705_600
    default: return nil
    }
}

struct AudioFailure: Error, LocalizedError, CustomStringConvertible {
    let message: String
    var description: String { message }
    var errorDescription: String? { message }
}
