import Foundation
import GeosminAudio

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: geosmin-decode <file> [seconds] [sacd-track]\n".utf8))
    exit(2)
}
let url = URL(fileURLWithPath: args[1])
let seconds = args.count >= 3 ? Double(args[2]) ?? 0.25 : 0.25
let track = args.count >= 4 ? Int(args[3]) ?? 1 : 1
let start = args.count >= 5 ? Double(args[4]) ?? 0 : 0
do {
    let preview = try previewPCM(url: url, sacdTrack: track, seconds: seconds, start: start)
    print("\(preview.kind) | \(preview.detail) | pcm \(preview.pcmRate) Hz | \(preview.frames) frames | peak \(preview.peak) | duration \(preview.duration)")
    if preview.frames == 0 || preview.peak == 0 {
        fputs("decode produced silence\n", stderr)
        exit(1)
    }
    let down = try previewResampled(url: url, sacdTrack: track, seconds: seconds, start: start, outputRate: 48_000)
    print("speaker 48000 Hz | \(down.frames) frames | peak \(down.peak)")
    if down.frames == 0 || down.peak == 0 {
        fputs("resample to 48 kHz produced silence\n", stderr)
        exit(1)
    }
    if preview.kind == "DSD64" || preview.kind == "DSD128" || preview.kind == "SACD" {
        let dop = try previewDoP(url: url, sacdTrack: track, frames: 64)
        print("dop \(dop.carrier) Hz | \(dop.frames) frames | markers \(dop.markersOK)")
        if !dop.markersOK { exit(1) }
    }
} catch {
    fputs("\(error)\n", stderr)
    exit(1)
}
