import AudioToolbox
import Foundation

final class StandardPCM: PCMReader {
    let sampleRate: Double
    let sourceBits: Int
    let duration: Double
    private(set) var position: Double = 0
    private(set) var readErrorCount: Int64 = 0
    private var file: ExtAudioFileRef?
    private var framesRead: Int64 = 0
    private let totalFrames: Int64

    init(url: URL) throws {
        var audioFile: ExtAudioFileRef?
        let status = ExtAudioFileOpenURL(url as CFURL, &audioFile)
        guard status == noErr, let audioFile else {
            throw AudioFailure(message: "Couldn't open \(url.lastPathComponent)")
        }
        var fileFormat = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var err = ExtAudioFileGetProperty(audioFile, kExtAudioFileProperty_FileDataFormat, &size, &fileFormat)
        guard err == noErr, fileFormat.mSampleRate > 0 else {
            ExtAudioFileDispose(audioFile)
            throw AudioFailure(message: "\(url.lastPathComponent) has no sample rate")
        }
        var client = AudioStreamBasicDescription(
            mSampleRate: fileFormat.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        err = ExtAudioFileSetProperty(audioFile, kExtAudioFileProperty_ClientDataFormat, size, &client)
        guard err == noErr else {
            ExtAudioFileDispose(audioFile)
            throw AudioFailure(message: "Couldn't decode \(url.lastPathComponent)")
        }
        var frames: Int64 = 0
        var frameSize = UInt32(MemoryLayout<Int64>.size)
        _ = ExtAudioFileGetProperty(audioFile, kExtAudioFileProperty_FileLengthFrames, &frameSize, &frames)
        file = audioFile
        sampleRate = fileFormat.mSampleRate
        sourceBits = Int(fileFormat.mBitsPerChannel)
        totalFrames = max(frames, 0)
        duration = frames > 0 ? Double(frames) / fileFormat.mSampleRate : 0
    }

    deinit {
        if let file { ExtAudioFileDispose(file) }
    }

    func read(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) -> Int {
        guard let file, frames > 0 else { return 0 }
        let interleaved = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
        defer { interleaved.deallocate() }
        interleaved.initialize(repeating: 0, count: frames * 2)
        let buffer = AudioBuffer(
            mNumberChannels: 2,
            mDataByteSize: UInt32(frames * 8),
            mData: UnsafeMutableRawPointer(interleaved)
        )
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
        var count = UInt32(frames)
        let err = withUnsafeMutablePointer(to: &list) { ptr in
            ExtAudioFileRead(file, &count, ptr)
        }
        // ExtAudioFileRead returns noErr on success (count is 0 at EOF) and a
        // negative OSStatus on error. Collapsing both into 0 let a genuine
        // decode error silently end the track, indistinguishable from a clean
        // finish; keep the graceful EOF return but make the error visible.
        guard err == noErr else {
            readErrorCount += 1
            fputs("ExtAudioFileRead failed (\(err)) - treating as end of track\n", stderr)
            return 0
        }
        let got = Int(count)
        for i in 0..<got {
            left[i] = interleaved[i * 2]
            right[i] = interleaved[i * 2 + 1]
        }
        framesRead += Int64(got)
        position = sampleRate > 0 ? Double(framesRead) / sampleRate : 0
        return got
    }

    func seek(to seconds: Double) -> Bool {
        guard let file else { return false }
        // Round to the nearest frame: Int64(...) truncates, so times whose
        // product lands a hair below the integer (4.35 s * 44100 =
        // 191834.99999999997) seeked one frame early.
        var frame = Int64((max(0, seconds) * sampleRate).rounded())
        if totalFrames > 0 { frame = min(frame, totalFrames) }
        guard ExtAudioFileSeek(file, frame) == noErr else { return false }
        framesRead = frame
        position = sampleRate > 0 ? Double(framesRead) / sampleRate : 0
        return true
    }
}
