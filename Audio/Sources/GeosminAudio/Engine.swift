#if os(iOS)
import AVFoundation
import AudioToolbox
import Foundation

public struct OutputDevice: Sendable, Equatable {
    public var name: String
    public var kind: String
    public var usb: Bool
    /// Wired output that can be asked for the file's sample rate. The speaker stays at 48 kHz.
    public var negotiates: Bool
    public var rate: Double
    /// Set when iOS stored this accessory as Other Device and will not send it audio.
    public var routeWarning: String = ""

    public var summary: String {
        guard rate > 0 else { return kind }
        return "\(kind) · \(formatHz(rate))"
    }

    public static let unknown = OutputDevice(name: "No output", kind: "Built-in", usb: false, negotiates: false, rate: 0)
}

public struct CapabilityRow: Sendable, Equatable, Identifiable {
    public var id: String { label }
    public let label: String
    public let detail: String
    public let opened: Bool
}

public struct PlaybackSnapshot: Sendable, Equatable {
    public var title: String
    public var formatLine: String
    public var detail: String
    public var routeLine: String
    public var isPlaying: Bool
    public var position: Double
    public var duration: Double
    public var ended: Bool

    public init(title: String, formatLine: String, detail: String, routeLine: String, isPlaying: Bool, position: Double, duration: Double, ended: Bool) {
        self.title = title
        self.formatLine = formatLine
        self.detail = detail
        self.routeLine = routeLine
        self.isPlaying = isPlaying
        self.position = position
        self.duration = duration
        self.ended = ended
    }

    public static let empty = PlaybackSnapshot(
        title: "",
        formatLine: "",
        detail: "",
        routeLine: "",
        isPlaying: false,
        position: 0,
        duration: 0,
        ended: false
    )
}

private let geosminRenderCallback: AURenderCallback = { refCon, _, _, _, frameCount, ioData in
    guard let ioData else { return noErr }
    let engine = Unmanaged<PlaybackEngine>.fromOpaque(refCon).takeUnretainedValue()
    engine.render(ioData, frames: Int(frameCount))
    return noErr
}

public struct QueuedTrack: Sendable, Equatable {
    public let url: URL
    public let sacdTrack: Int?
    public let title: String
    public let cueStart: Double?
    public let cueEnd: Double?

    public init(
        url: URL,
        sacdTrack: Int? = nil,
        title: String,
        cueStart: Double? = nil,
        cueEnd: Double? = nil
    ) {
        self.url = url
        self.sacdTrack = sacdTrack
        self.title = title
        self.cueStart = cueStart
        self.cueEnd = cueEnd
    }
}

public final class PlaybackEngine {
    private struct TrackState {
        let spec: QueuedTrack
        let facts: TrackFacts
        let routeName: String
        let line: String
        let route: String
        let duration: Double
    }

    private struct TrackTransition {
        let startFrame: Int64
        let track: TrackState
    }

    private let lock = NSLock()
    private let gate = NSLock()
    private let decodeQueue = DispatchQueue(label: "geosmin.decode")
    private lazy var ring = ByteRing(bytes: 8 * 1_411_200 * 2)
    private var unit: AudioComponentInstance?
    private var audioEngine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var pull: Pull?
    private var running = false
    private var paused = false
    private var eof = false
    private var ended = false
    private var decodeActive = false
    /// Bumped every time a decode loop is (re)launched so a superseded
    /// instance's defer cannot clear `decodeActive` out from under its
    /// replacement.
    private var decodeGeneration = 0
    /// Whether the output unit/engine is actually started. The system stops
    /// it behind our back during audio interruptions, so resume() checks this
    /// to restart the hardware instead of only clearing `paused`.
    private var unitStarted = false
    private var useDoP = false
    private var negotiating = false
    private var sessionActive = false
    private var verifiedCarriers: [String: Set<Int>] = [:]
    private var renderedFrames: Int64 = 0
    private var decodedFrames: Int64 = 0
    private var currentTrackStartFrame: Int64 = 0
    private var playingTrack: TrackState?
    private var decodingTrack: TrackState?
    private var nextTrack: QueuedTrack?
    private var transitions: [TrackTransition] = []
    private var completedTransitions = 0
    private var pendingSeek: Double?
    private var dopPhase = 0
    private var resetDoPPhase = false
    private var dopScratch = [UInt8](repeating: 0, count: 8192 * 4)
    private var pcmScratch = [UInt8](repeating: 0, count: 8192 * 8)
    private let dacCapacity = 16384
    private var dacInterleaved: UnsafeMutablePointer<Int32>?
    private var dacLeft: UnsafeMutablePointer<Int32>?
    private var dacRight: UnsafeMutablePointer<Int32>?
    private var title = ""
    private var formatLine = ""
    private var detail = ""
    private var routeLine = ""
    private var duration = 0.0
    private var actualRate = 48_000.0

    public init() {}

    deinit {
        // Safety net: the RemoteIO render callback's refCon is an unretained
        // pointer, so releasing this object while the unit still runs would
        // leave the callback firing against freed memory. Tear the hardware
        // down first. A running decode loop cannot be active here: its queue
        // closure captures self weakly and holds it strongly only for the
        // duration of the call; the AVAudioEngine source node also captures
        // self weakly and is safe by construction.
        if let unit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            self.unit = nil
        }
        audioEngine?.stop()
        if let dacInterleaved {
            dacInterleaved.deallocate()
            self.dacInterleaved = nil
        }
        if let dacLeft {
            dacLeft.deallocate()
            self.dacLeft = nil
        }
        if let dacRight {
            dacRight.deallocate()
            self.dacRight = nil
        }
    }

    public func snapshot() -> PlaybackSnapshot {
        lock.lock()
        defer { lock.unlock() }
        advanceTransitionsLocked()
        let elapsed = max(0, renderedFrames - currentTrackStartFrame)
        let position = actualRate > 0 ? Double(elapsed) / actualRate : 0
        return PlaybackSnapshot(
            title: title,
            formatLine: formatLine,
            detail: detail,
            routeLine: routeLine,
            isPlaying: running && !paused && (unit != nil || audioEngine != nil),
            position: min(max(0, position), duration > 0 ? duration : position),
            duration: duration,
            ended: ended
        )
    }

    public func setNext(_ next: QueuedTrack?) {
        lock.lock()
        nextTrack = next
        lock.unlock()
    }

    public func consumeTransitions() -> Int {
        lock.lock()
        defer { lock.unlock() }
        advanceTransitionsLocked()
        let count = completedTransitions
        completedTransitions = 0
        return count
    }

    public func clearCarrierCache() {
        lock.lock()
        verifiedCarriers.removeAll()
        sessionActive = false
        lock.unlock()
    }

    public func acknowledgeEnd() {
        lock.lock()
        ended = false
        lock.unlock()
    }

    public func play(
        url: URL,
        sacdTrack: Int?,
        title: String,
        cueStart: Double? = nil,
        cueEnd: Double? = nil,
        next: QueuedTrack? = nil
    ) throws {
        // Runs on the caller's thread. The session and CoreAudio calls below
        // have no main-thread requirement, and the heavy parts (file open,
        // rate negotiation polling, the prebuffer wait) used to bounce onto
        // the main thread via DispatchQueue.main.sync - freezing the UI for
        // seconds on every track change. Callers marshal results back to
        // main themselves.
        gate.lock()
        defer { gate.unlock() }
        stopUnlocked()
        let opened = try openAudio(url: url, sacdTrack: sacdTrack)
        let facts: TrackFacts
        switch opened {
        case .pcm(_, let f), .dsd(_, let f): facts = f
        }
        let session = AVAudioSession.sharedInstance()
        let current = Self.device(from: session)
        // DSD256 becomes 352.8 kHz after conversion, which fits in a 384 kHz PCM
        // limit. Support is the DoP carrier: 705.6 kHz for DSD256, 176.4 for SACD.
        let openedRate: RouteSample
        let rate: Double
        if current.negotiates, let dsd = facts.dsdRate {
            guard let carrier = dopCarrier(dsdRate: dsd) else {
                throw AudioFailure(message: "Your DAC does not support \(facts.kind)")
            }
            let alreadyVerified: Bool = {
                lock.lock()
                defer { lock.unlock() }
                return verifiedCarriers[current.name]?.contains(Int(carrier)) == true
            }()
            if !alreadyVerified {
                let carrierOpen = try activateSession(preferred: carrier, forceReset: true)
                guard rateMatches(carrier, carrierOpen.rate) else {
                    throw AudioFailure(message: "Your DAC does not support \(facts.kind)")
                }
                lock.lock()
                verifiedCarriers[carrierOpen.name, default: []].insert(Int(carrier))
                lock.unlock()
            }
            let pcmAsk = min(max(facts.pcmRate, 48_000), 768_000)
            openedRate = try activateSession(preferred: pcmAsk, forceReset: false)
            rate = openedRate.rate > 0 ? openedRate.rate : pcmAsk
        } else {
            let request = outputRequest(facts: facts, negotiates: current.negotiates, allowsDoP: false)
            openedRate = try activateSession(preferred: request.rate, forceReset: false)
            if openedRate.negotiates && openedRate.rate < request.rate * 0.98 {
                throw AudioFailure(message: "Your DAC does not support \(facts.detail)")
            }
            rate = openedRate.rate > 0 ? openedRate.rate : 48_000
        }
        let reader = pcmReader(from: opened)
        let startOffset = cueStart ?? 0
        if startOffset > 0.05 {
            // Honored, not discarded: a failed seek would otherwise play the
            // backing file from 0 - the album opening instead of the
            // requested CUE track - with no signal to the user.
            guard reader.seek(to: startOffset) else {
                throw AudioFailure(message: "Couldn't start \(title) at its cue position")
            }
        }
        let maxSourceFrames: Int64? = cueEnd.map { end in
            Int64(max(0, end - startOffset) * reader.sampleRate)
        }
        let effectiveDuration: Double
        if cueStart != nil || cueEnd != nil {
            effectiveDuration = max(0, (cueEnd ?? facts.duration) - startOffset)
        } else {
            effectiveDuration = facts.duration
        }
        let resampling = makePull(
            reader: reader,
            outputRate: rate,
            maxSourceFrames: maxSourceFrames,
            startOutputFrame: 0
        )
        let activePull: Pull = .pcm(resampling)
        if openedRate.negotiates {
            // A USB DAC clocks from an integer stream. Float samples reach it as silence.
            try prepareUnit(rate: rate, integer: true, planar: true)
        } else {
            try preparePCMEngine(rate: rate)
        }
        let line = "\(facts.kind) · \(formatHz(rate)) PCM"
        let route = "\(openedRate.name) · \(facts.detail) playing at \(formatHz(rate))"
        let spec = QueuedTrack(url: url, sacdTrack: sacdTrack, title: title, cueStart: cueStart, cueEnd: cueEnd)
        let initialTrack = TrackState(
            spec: spec,
            facts: facts,
            routeName: openedRate.name,
            line: line,
            route: route,
            duration: effectiveDuration
        )
        lock.lock()
        pull = activePull
        useDoP = false
        negotiating = openedRate.negotiates
        running = true
        paused = false
        eof = false
        ended = false
        decodeActive = true
        renderedFrames = 0
        decodedFrames = 0
        currentTrackStartFrame = 0
        playingTrack = initialTrack
        decodingTrack = initialTrack
        nextTrack = next
        transitions = []
        completedTransitions = 0
        pendingSeek = nil
        dopPhase = 0
        actualRate = rate
        duration = effectiveDuration
        self.title = title
        formatLine = line
        detail = facts.detail
        routeLine = route
        lock.unlock()
        ring.reset()
        decodeQueue.async { [weak self] in self?.decodeLoop() }
        // Prebuffer at least one scratch chunk (8192 stereo frames = 64 KB).
        // Starting on less than that guarantees an underrun in the first
        // callback at high rates, where a single callback spans 15 360 frames.
        let deadline = Date().addingTimeInterval(0.6)
        while Date() < deadline {
            if ring.available >= 65_536 || currentEOF { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        if let audioEngine {
            do {
                try audioEngine.start()
            } catch {
                stopUnlocked()
                throw AudioFailure(message: "Couldn't start audio (\(error.localizedDescription))")
            }
        } else if let unit {
            let status = AudioOutputUnitStart(unit)
            if status != noErr {
                stopUnlocked()
                throw AudioFailure(message: "Couldn't start audio (\(status))")
            }
        } else {
            stopUnlocked()
            throw AudioFailure(message: "Audio output was not created")
        }
        lock.lock()
        unitStarted = true
        lock.unlock()
    }

    public func pause() {
        lock.lock()
        paused = true
        lock.unlock()
    }

    /// Resumes a paused (or interruption-stopped) track. Returns false when
    /// nothing is running, so callers can fall back to starting over. The
    /// system stops our output unit behind our back during an audio
    /// interruption; when the engine still believes it is running, restart
    /// the hardware before clearing `paused`, or playback would claim to run
    /// over silence.
    @discardableResult
    public func resume() -> Bool {
        gate.lock()
        defer { gate.unlock() }
        lock.lock()
        let wasRunning = running
        let started = unitStarted
        lock.unlock()
        guard wasRunning else { return false }
        if !started {
            try? AVAudioSession.sharedInstance().setActive(true)
            if let unit {
                AudioOutputUnitStart(unit)
            } else if let audioEngine {
                try? audioEngine.start()
            }
            lock.lock()
            unitStarted = true
            lock.unlock()
        }
        lock.lock()
        paused = false
        lock.unlock()
        return true
    }

    /// An audio interruption began: the system stopped the output unit
    /// without telling us. Mark the hardware as not started so the next
    /// resume() restarts it, and hold the decode thread.
    public func noteInterruptionBegan() {
        lock.lock()
        unitStarted = false
        if running { paused = true }
        lock.unlock()
    }

    /// An audio interruption ended. Resumes only when the system says the
    /// app should; otherwise the track stays paused for the user.
    public func noteInterruptionEnded(shouldResume: Bool) {
        guard shouldResume else { return }
        _ = resume()
    }

    /// Whether the running session is tuned for a rate-negotiating route
    /// (USB DAC or wired headphones). A route change to an output that does
    /// not negotiate leaves that tuning meaningless.
    public var isNegotiatingSession: Bool {
        lock.lock()
        defer { lock.unlock() }
        return negotiating && running
    }

    public func seek(to seconds: Double) {
        lock.lock()
        pendingSeek = max(0, seconds)
        resetDoPPhase = true
        eof = false
        ended = false
        // A track that ended naturally left the decode thread dead but the
        // pull and the output unit alive; seeking must bring the decoder
        // back or the pendingSeek would sit unconsumed and the UI would
        // claim a position that never plays. decodeActive can read stale
        // while a dying loop is between its return and its defer, so
        // !running flags a relaunch too.
        let relaunch = pull != nil && (!decodeActive || !running)
        lock.unlock()
        if relaunch {
            // The relaunch re-validates under the lifecycle gate on a
            // background hop: a concurrent stop()/play() could otherwise
            // tear the session down mid-flight, and a loop relaunched
            // against a stopped engine would never see running=false and
            // would wedge the stop's decodeQueue.sync. The gate can also be
            // held by a running play() setup - blocking the UI slider on it
            // would reintroduce main-thread stalls.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.relaunchDecoderIfStalled()
            }
        }
    }

    private func relaunchDecoderIfStalled() {
        gate.lock()
        lock.lock()
        let restart = pull != nil && (!decodeActive || !running)
        if restart {
            running = true
            decodeActive = true
            // Supersede any loop still unwinding, so its defer cannot clear
            // decodeActive out from under the replacement.
            decodeGeneration &+= 1
        }
        lock.unlock()
        gate.unlock()
        if restart {
            decodeQueue.async { [weak self] in self?.decodeLoop() }
        }
    }

    public func describeOutput() -> OutputDevice {
        Self.device(from: AVAudioSession.sharedInstance())
    }

    public func probeCapabilities() throws -> [CapabilityRow] {
        // Runs on the caller's thread: the seven rate probes each deactivate
        // and reactivate the session, poll for the hardware rate, and sleep
        // 0.35 s between asks. Bouncing that onto the main thread froze the
        // UI for the whole probe; the caller reports results on main.
        gate.lock()
        defer { gate.unlock() }
        stopUnlocked()
        let checks: [(String, Double)] = [
            ("96 kHz PCM", 96_000),
            ("192 kHz PCM", 192_000),
            ("384 kHz PCM", 384_000),
            ("32-bit 768 kHz", 768_000),
            ("DSD64 DoP", 176_400),
            ("DSD128 DoP", 352_800),
            ("DSD256 DoP", 705_600),
        ]
        var rows: [CapabilityRow] = []
        for (label, rate) in checks {
            var sample = try activateSession(preferred: rate)
            if !rateMatches(rate, sample.rate), let hardware = confirmHardwareRate(rate), rateMatches(rate, hardware) {
                sample = RouteSample(rate: hardware, usb: sample.usb, negotiates: sample.negotiates, name: sample.name)
            }
            let opened = rateMatches(rate, sample.rate)
            let detail = opened
                ? "Opened \(formatHz(sample.rate))"
                : "Asked \(formatHz(rate)), opened \(formatHz(sample.rate))"
            rows.append(CapabilityRow(label: label, detail: detail, opened: opened))
            // A desktop DAC keeps the previous rate for a moment. Let it drop before the next ask.
            Thread.sleep(forTimeInterval: 0.35)
        }
        _ = try? activateSession(preferred: 48_000)
        return rows
    }

    public func stop() {
        gate.lock()
        defer { gate.unlock() }
        stopUnlocked()
    }

    private func stopUnlocked() {
        lock.lock()
        running = false
        paused = false
        lock.unlock()
        if let unit {
            AudioOutputUnitStop(unit)
        }
        audioEngine?.stop()
        decodeQueue.sync {}
        disposeUnit()
        disposePCMEngine()
        lock.lock()
        pull = nil
        eof = false
        ended = false
        decodeActive = false
        unitStarted = false
        playingTrack = nil
        decodingTrack = nil
        nextTrack = nil
        transitions = []
        completedTransitions = 0
        currentTrackStartFrame = 0
        renderedFrames = 0
        decodedFrames = 0
        // Clear the displayed state too. A stopped engine that keeps its last
        // title and duration makes the player's resume branch no-op: the play
        // button after "queue finished" would sit dead over a stale snapshot,
        // and the slider would keep showing the finished track's position.
        title = ""
        formatLine = ""
        detail = ""
        routeLine = ""
        duration = 0
        actualRate = 48_000
        lock.unlock()
        ring.reset()
    }

    private func advanceTransitionsLocked() {
        while let first = transitions.first, renderedFrames >= first.startFrame {
            transitions.removeFirst()
            currentTrackStartFrame = first.startFrame
            playingTrack = first.track
            title = first.track.spec.title
            formatLine = first.track.line
            detail = first.track.facts.detail
            routeLine = first.track.route
            duration = first.track.duration
            completedTransitions += 1
        }
    }

    fileprivate func render(_ data: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let buffers = UnsafeMutableAudioBufferListPointer(data)
        guard frames > 0 else { return }
        lock.lock()
        let isPaused = paused
        let dop = useDoP
        let isEOF = eof
        if resetDoPPhase {
            dopPhase = 0
            resetDoPPhase = false
        }
        lock.unlock()
        if dop {
            renderDoP(buffers, frames: frames, paused: isPaused, eof: isEOF)
        } else {
            renderIntegerPCM(data, frames: frames)
        }
    }

    private var currentEOF: Bool {
        lock.lock()
        defer { lock.unlock() }
        return eof
    }

    private func preparePCMEngine(rate: Double) throws {
        try installPCMEngine(rate: rate)
    }

    private func installPCMEngine(rate: Double) throws {
        disposePCMEngine()
        let engine = AVAudioEngine()
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false) else {
            throw AudioFailure(message: "Couldn't make a \(formatHz(rate)) playback format")
        }
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList in
            guard let self else { return noErr }
            self.renderPCM(audioBufferList, frames: Int(frameCount))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1
        engine.prepare()
        audioEngine = engine
        sourceNode = node
    }

    private func disposePCMEngine() {
        audioEngine?.stop()
        if let sourceNode, let audioEngine {
            audioEngine.detach(sourceNode)
        }
        sourceNode = nil
        audioEngine = nil
    }

    private func renderPCM(_ data: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let buffers = UnsafeMutableAudioBufferListPointer(data)
        guard frames > 0 else { return }
        lock.lock()
        let isPaused = paused
        let isEOF = eof
        lock.unlock()
        if isPaused || buffers.isEmpty {
            for buffer in buffers {
                guard let mData = buffer.mData else { continue }
                memset(mData, 0, Int(buffer.mDataByteSize))
            }
            return
        }
        let interleaved = buffers.count < 2
        var done = 0
        var short = false
        while done < frames {
            let n = min(pcmScratch.count / 8, frames - done)
            let got = pcmScratch.withUnsafeMutableBufferPointer { buf in
                ring.read(buf.baseAddress!, count: n * 8)
            }
            let wholeFrames = got / 8
            pcmScratch.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Float.self).baseAddress!
                if interleaved {
                    guard let mData = buffers[0].mData else { return }
                    let out = mData.assumingMemoryBound(to: Float.self)
                    for i in 0..<(wholeFrames * 2) {
                        out[done * 2 + i] = clip(samples[i])
                    }
                    if wholeFrames < n {
                        for i in (wholeFrames * 2)..<(n * 2) { out[done * 2 + i] = 0 }
                    }
                } else if buffers.count >= 2, let leftData = buffers[0].mData, let rightData = buffers[1].mData {
                    let left = leftData.assumingMemoryBound(to: Float.self)
                    let right = rightData.assumingMemoryBound(to: Float.self)
                    for i in 0..<wholeFrames {
                        left[done + i] = clip(samples[i * 2])
                        right[done + i] = clip(samples[i * 2 + 1])
                    }
                    if wholeFrames < n {
                        for i in wholeFrames..<n {
                            left[done + i] = 0
                            right[done + i] = 0
                        }
                    }
                }
            }
            if wholeFrames < n { short = true }
            lock.lock()
            renderedFrames += Int64(wholeFrames)
            advanceTransitionsLocked()
            lock.unlock()
            done += n
            if short {
                zeroTail(buffers, from: done, to: frames, sampleSize: MemoryLayout<Float>.size)
                break
            }
        }
        if short && isEOF {
            lock.lock()
            ended = true
            running = false
            lock.unlock()
        }
    }

    /// Zero-fill frames [start, end) of every buffer in a callback. An
    /// underrun breaks the fill loop early; when one callback spans more
    /// frames than a scratch chunk (768 kHz delivers 15 360 frames at a
    /// 20 ms buffer), the tail past `done` would otherwise reach the DAC
    /// uninitialized - a noise burst on every underrun.
    private func zeroTail(_ buffers: UnsafeMutableAudioBufferListPointer, from start: Int, to end: Int, sampleSize: Int) {
        guard end > start else { return }
        for buffer in buffers {
            guard let mData = buffer.mData else { continue }
            let channels = max(Int(buffer.mNumberChannels), 1)
            let strideBytes = channels * sampleSize
            memset(mData.advanced(by: start * strideBytes), 0, (end - start) * strideBytes)
        }
    }

    private func clip(_ sample: Float) -> Float {
        min(1, max(-1, sample))
    }

    /// USB playback. Remote I/O delivers silence if these buffers are filled with floats.
    private func renderIntegerPCM(_ data: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let buffers = UnsafeMutableAudioBufferListPointer(data)
        guard frames > 0 else { return }
        let planar = buffers.count >= 2
        let interleaved = bindDACBuffer(buffers, frames: frames, planar: planar)
        guard interleaved != nil || planar else { return }
        lock.lock()
        let isPaused = paused
        let isEOF = eof
        lock.unlock()
        if isPaused {
            if planar, buffers.count >= 2 {
                if let left = buffers[0].mData { memset(left, 0, frames * 4) }
                if let right = buffers[1].mData { memset(right, 0, frames * 4) }
            } else if let mData = buffers.first?.mData {
                memset(mData, 0, frames * 8)
            }
            return
        }
        var done = 0
        var short = false
        while done < frames {
            let n = min(pcmScratch.count / 8, frames - done)
            let got = pcmScratch.withUnsafeMutableBufferPointer { buf in
                ring.read(buf.baseAddress!, count: n * 8)
            }
            let wholeFrames = got / 8
            pcmScratch.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Float.self).baseAddress!
                if planar, buffers.count >= 2, let leftData = buffers[0].mData, let rightData = buffers[1].mData {
                    let left = leftData.assumingMemoryBound(to: Int32.self)
                    let right = rightData.assumingMemoryBound(to: Int32.self)
                    for i in 0..<wholeFrames {
                        left[done + i] = quantize(samples[i * 2])
                        right[done + i] = quantize(samples[i * 2 + 1])
                    }
                    if wholeFrames < n {
                        for i in wholeFrames..<n {
                            left[done + i] = 0
                            right[done + i] = 0
                        }
                    }
                } else if let mData = buffers.first?.mData {
                    let out = mData.assumingMemoryBound(to: Int32.self)
                    for i in 0..<wholeFrames {
                        out[(done + i) * 2] = quantize(samples[i * 2])
                        out[(done + i) * 2 + 1] = quantize(samples[i * 2 + 1])
                    }
                    if wholeFrames < n {
                        for i in wholeFrames..<n {
                            out[(done + i) * 2] = 0
                            out[(done + i) * 2 + 1] = 0
                        }
                    }
                }
            }
            if wholeFrames < n { short = true }
            lock.lock()
            renderedFrames += Int64(wholeFrames)
            advanceTransitionsLocked()
            lock.unlock()
            done += n
            if short {
                zeroTail(buffers, from: done, to: frames, sampleSize: MemoryLayout<Int32>.size)
                break
            }
        }
        if short && isEOF {
            lock.lock()
            ended = true
            running = false
            lock.unlock()
        }
    }

    private func bindDACBuffer(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, planar: Bool) -> UnsafeMutablePointer<Int32>? {
        guard frames <= dacCapacity else { return buffers.first?.mData?.assumingMemoryBound(to: Int32.self) }
        ensureDACStorage()
        if planar, buffers.count >= 2 {
            if buffers[0].mData == nil, let dacLeft {
                buffers[0].mData = UnsafeMutableRawPointer(dacLeft)
                buffers[0].mDataByteSize = UInt32(frames * 4)
                buffers[0].mNumberChannels = 1
            }
            if buffers[1].mData == nil, let dacRight {
                buffers[1].mData = UnsafeMutableRawPointer(dacRight)
                buffers[1].mDataByteSize = UInt32(frames * 4)
                buffers[1].mNumberChannels = 1
            }
            return nil
        }
        if buffers.first?.mData == nil, let dacInterleaved {
            buffers[0].mData = UnsafeMutableRawPointer(dacInterleaved)
            buffers[0].mDataByteSize = UInt32(frames * 8)
            buffers[0].mNumberChannels = 2
        }
        return buffers.first?.mData?.assumingMemoryBound(to: Int32.self)
    }

    private func quantize(_ sample: Float) -> Int32 {
        let clamped = min(1, max(-1, sample))
        if clamped >= 1 { return Int32.max }
        if clamped <= -1 { return -Int32.max }
        return Int32((Double(clamped) * 2147483647).rounded())
    }

    private func renderDoP(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, paused: Bool, eof: Bool) {
        let planar = buffers.count >= 2 && buffers[0].mData != nil && buffers[1].mData != nil
        guard planar || buffers.first?.mData != nil else { return }
        let limit = min(frames, dopScratch.count / 4)
        var done = 0
        while done < frames {
            let n = min(limit, frames - done)
            let gotFrames: Int
            if paused {
                gotFrames = 0
            } else {
                let got = dopScratch.withUnsafeMutableBufferPointer { buf in
                    ring.read(buf.baseAddress!, count: n * 4)
                }
                gotFrames = got / 4
            }
            dopScratch.withUnsafeBufferPointer { buf in
                let left = planar ? buffers[0].mData?.assumingMemoryBound(to: Int32.self) : nil
                let right = planar ? buffers[1].mData?.assumingMemoryBound(to: Int32.self) : nil
                let interleaved = buffers.first?.mData?.assumingMemoryBound(to: Int32.self)
                for i in 0..<n {
                    let marker: UInt32 = (dopPhase & 1) == 0 ? 0x05 : 0xFA
                    dopPhase += 1
                    let b0: UInt8
                    let b1: UInt8
                    let b2: UInt8
                    let b3: UInt8
                    if i < gotFrames {
                        b0 = buf[i * 4]
                        b1 = buf[i * 4 + 1]
                        b2 = buf[i * 4 + 2]
                        b3 = buf[i * 4 + 3]
                    } else {
                        b0 = dsdSilenceByte
                        b1 = dsdSilenceByte
                        b2 = dsdSilenceByte
                        b3 = dsdSilenceByte
                    }
                    let wordL = ((marker << 16) | (UInt32(b0) << 8) | UInt32(b1)) << 8
                    let wordR = ((marker << 16) | (UInt32(b2) << 8) | UInt32(b3)) << 8
                    if let left, let right {
                        left[done + i] = Int32(bitPattern: wordL)
                        right[done + i] = Int32(bitPattern: wordR)
                    } else if let interleaved {
                        interleaved[(done + i) * 2] = Int32(bitPattern: wordL)
                        interleaved[(done + i) * 2 + 1] = Int32(bitPattern: wordR)
                    }
                }
            }
            if !paused {
                lock.lock()
                renderedFrames += Int64(gotFrames)
                lock.unlock()
            }
            if gotFrames < n && eof && !paused {
                lock.lock()
                ended = true
                running = false
                lock.unlock()
            }
            done += n
        }
    }

    private func makePull(
        reader: PCMReader,
        outputRate: Double,
        maxSourceFrames: Int64?,
        startOutputFrame: Int64
    ) -> ResamplingPull {
        let resampling = ResamplingPull(
            reader: reader,
            outputRate: outputRate,
            maxSourceFrames: maxSourceFrames,
            startOutputFrame: startOutputFrame
        )
        resampling.onTrackEnd = { [weak self] boundaryFrame, currentReader in
            self?.chainNext(
                boundaryFrame: boundaryFrame,
                requireSameSourceRate: true,
                currentReader: currentReader
            )
        }
        return resampling
    }

    /// Opens the queued next track on the decode thread and chains it directly into the live ring buffer.
    private func chainNext(
        boundaryFrame: Int64,
        requireSameSourceRate: Bool,
        currentReader: PCMReader?
    ) -> ResamplingPull.Segment? {
        lock.lock()
        let next = nextTrack
        let current = decodingTrack
        let isNegotiating = negotiating
        let rate = actualRate
        lock.unlock()
        guard let next else { return nil }

        // Contiguous CUE track inside the same backing audio file needs no reopen or seek.
        if let current,
           next.url == current.spec.url,
           next.sacdTrack == nil,
           let curEnd = current.spec.cueEnd,
           let nextStart = next.cueStart,
           abs(nextStart - curEnd) < 0.05,
           let reader = currentReader {
            let nextLimit: Int64? = next.cueEnd.map { Int64(max(0, $0 - nextStart) * reader.sampleRate) }
            let nextDuration = max(0, (next.cueEnd ?? current.facts.duration) - nextStart)
            let state = TrackState(
                spec: next,
                facts: current.facts,
                routeName: current.routeName,
                line: current.line,
                route: current.route,
                duration: nextDuration
            )
            lock.lock()
            guard nextTrack == next else {
                lock.unlock()
                return nil
            }
            nextTrack = nil
            decodingTrack = state
            transitions.append(TrackTransition(startFrame: boundaryFrame, track: state))
            lock.unlock()
            return ResamplingPull.Segment(reader: reader, maxSourceFrames: nextLimit)
        }

        guard let opened = try? openAudio(url: next.url, sacdTrack: next.sacdTrack) else { return nil }
        let facts: TrackFacts
        switch opened {
        case .pcm(_, let f), .dsd(_, let f): facts = f
        }

        if isNegotiating {
            if let dsd = facts.dsdRate {
                // Only chain DSD tracks when the DAC already proved this exact DSD rate and PCM output rate.
                guard current?.facts.dsdRate == dsd else { return nil }
                let pcmAsk = min(max(facts.pcmRate, 48_000), 768_000)
                guard rateMatches(pcmAsk, rate) else { return nil }
            } else {
                let wanted = outputRequest(facts: facts, negotiates: true, allowsDoP: false).rate
                guard rateMatches(wanted, rate) else { return nil }
            }
        }

        let reader = pcmReader(from: opened)
        if requireSameSourceRate {
            guard let currentReader, abs(reader.sampleRate - currentReader.sampleRate) < 1 else {
                return nil
            }
        }
        let startOffset = next.cueStart ?? 0
        if startOffset > 0.05 {
            // A failed seek must not chain the successor into playing the
            // backing file from its start; drop the chain instead and let
            // the current track end so the queue advance restarts properly.
            guard reader.seek(to: startOffset) else { return nil }
        }
        let nextLimit: Int64? = next.cueEnd.map { Int64(max(0, $0 - startOffset) * reader.sampleRate) }
        let nextDuration: Double
        if next.cueStart != nil || next.cueEnd != nil {
            nextDuration = max(0, (next.cueEnd ?? facts.duration) - startOffset)
        } else {
            nextDuration = facts.duration
        }
        let routeName = current?.routeName ?? describeOutput().name
        let line = "\(facts.kind) · \(formatHz(rate)) PCM"
        let route = "\(routeName) · \(facts.detail) playing at \(formatHz(rate))"
        let state = TrackState(
            spec: next,
            facts: facts,
            routeName: routeName,
            line: line,
            route: route,
            duration: nextDuration
        )
        lock.lock()
        guard nextTrack == next else {
            lock.unlock()
            return nil
        }
        nextTrack = nil
        decodingTrack = state
        transitions.append(TrackTransition(startFrame: boundaryFrame, track: state))
        lock.unlock()
        return ResamplingPull.Segment(reader: reader, maxSourceFrames: nextLimit)
    }

    private func decodeLoop() {
        lock.lock()
        decodeGeneration &+= 1
        let generation = decodeGeneration
        lock.unlock()
        let left = UnsafeMutablePointer<Float>.allocate(capacity: 2048)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: 2048)
        let dopBytes = UnsafeMutablePointer<UInt8>.allocate(capacity: 2048 * 4)
        let dsdL = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        let dsdR = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer {
            left.deallocate()
            right.deallocate()
            dopBytes.deallocate()
            dsdL.deallocate()
            dsdR.deallocate()
            lock.lock()
            // A relaunched loop owns the flag now; a superseded instance
            // must not clear it and strand the live decoder.
            if decodeGeneration == generation {
                decodeActive = false
            }
            lock.unlock()
        }
        while true {
            lock.lock()
            let alive = running
            let hold = paused
            let seek = pendingSeek
            pendingSeek = nil
            var active = pull
            let rate = actualRate
            lock.unlock()
            if !alive { break }
            if let seek {
                active = performSeek(to: seek, currentPull: active, rate: rate)
            }
            let maxBuffered = min(max(Int(rate) * 8 * 4, 65_536), ring.capacity - 16_384)
            if hold || ring.available >= maxBuffered || ring.free < 16_384 {
                Thread.sleep(forTimeInterval: 0.004)
                continue
            }
            switch active {
            case .pcm(let pcmPull):
                let n = pcmPull.read(left: left, right: right, frames: 1024)
                if n == 0 {
                    lock.lock()
                    let boundary = decodedFrames
                    lock.unlock()
                    if let segment = chainNext(boundaryFrame: boundary, requireSameSourceRate: false, currentReader: nil) {
                        let nextPull = makePull(
                            reader: segment.reader,
                            outputRate: rate,
                            maxSourceFrames: segment.maxSourceFrames,
                            startOutputFrame: boundary
                        )
                        lock.lock()
                        pull = .pcm(nextPull)
                        lock.unlock()
                        continue
                    }
                    lock.lock()
                    eof = true
                    lock.unlock()
                    return
                }
                var interleaved = [Float](repeating: 0, count: n * 2)
                for i in 0..<n {
                    interleaved[i * 2] = left[i]
                    interleaved[i * 2 + 1] = right[i]
                }
                interleaved.withUnsafeBytes { raw in
                    _ = ring.write(raw.bindMemory(to: UInt8.self).baseAddress!, count: n * 8)
                }
                lock.lock()
                decodedFrames += Int64(n)
                lock.unlock()
            case .dop(let source):
                let got = source.readBytes(left: dsdL, right: dsdR, count: 2048)
                let whole = got - (got % 2)
                let frames = whole / 2
                if frames == 0 {
                    lock.lock()
                    eof = true
                    lock.unlock()
                    return
                }
                for i in 0..<frames {
                    dopBytes[i * 4] = dsdL[i * 2]
                    dopBytes[i * 4 + 1] = dsdL[i * 2 + 1]
                    dopBytes[i * 4 + 2] = dsdR[i * 2]
                    dopBytes[i * 4 + 3] = dsdR[i * 2 + 1]
                }
                _ = ring.write(dopBytes, count: frames * 4)
            case nil:
                return
            }
        }
    }

    private func performSeek(to displayedSeconds: Double, currentPull: Pull?, rate: Double) -> Pull? {
        lock.lock()
        let playing = playingTrack
        let decoding = decodingTrack
        let firstQueued = transitions.first?.track.spec
        let alreadyChained = playing?.spec != decoding?.spec
        if alreadyChained {
            transitions.removeAll()
            decodingTrack = playing
            if nextTrack == nil {
                nextTrack = firstQueued ?? decoding?.spec
            }
        }
        lock.unlock()

        let offset = max(0, displayedSeconds)
        let cueStart = playing?.spec.cueStart ?? 0
        let fileSeconds = cueStart + offset
        // Nearest output frame, not truncated (matches the reader rounding).
        let seekOutFrame = Int64((offset * rate).rounded())
        var targetPull = currentPull

        if alreadyChained, let playing,
           let opened = try? openAudio(url: playing.spec.url, sacdTrack: playing.spec.sacdTrack) {
            let reader = pcmReader(from: opened)
            _ = reader.seek(to: fileSeconds)
            let limit: Int64? = playing.spec.cueEnd.map { Int64(max(0, $0 - fileSeconds) * reader.sampleRate) }
            let rebuilt = makePull(
                reader: reader,
                outputRate: rate,
                maxSourceFrames: limit,
                startOutputFrame: seekOutFrame
            )
            targetPull = .pcm(rebuilt)
            lock.lock()
            pull = targetPull
            lock.unlock()
        } else if let targetPull {
            switch targetPull {
            case .pcm(let pcmPull):
                let limit: Int64? = playing?.spec.cueEnd.map { Int64(max(0, $0 - fileSeconds) * pcmPull.sourceRate) }
                _ = pcmPull.seek(to: fileSeconds, maxSourceFrames: limit, outputFrame: seekOutFrame)
            case .dop(let source):
                _ = source.seek(to: fileSeconds)
            }
        }

        // Producer-side discard: performSeek runs on the decode thread, the
        // ring's only writer, so the consumer adopts the snapshot on its
        // next callback. Pre-seek bytes drop; anything written after this
        // point is new post-seek audio and is kept. (The old whole-ring
        // reset() blocked the render callback on a mutex mid-playback.)
        ring.discardBuffered()
        lock.lock()
        renderedFrames = seekOutFrame
        decodedFrames = seekOutFrame
        currentTrackStartFrame = 0
        eof = false
        ended = false
        lock.unlock()
        return targetPull
    }

    private struct RouteSample {
        let rate: Double
        let usb: Bool
        let negotiates: Bool
        let name: String
    }

    private func activateSession(preferred: Double, forceReset: Bool = true) throws -> RouteSample {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [])
        let current = Self.device(from: session)
        let alreadyActive: Bool = {
            lock.lock()
            defer { lock.unlock() }
            return sessionActive
        }()
        if !forceReset && alreadyActive && session.sampleRate > 0 {
            if !current.negotiates || rateMatches(preferred, session.sampleRate) {
                return RouteSample(
                    rate: session.sampleRate,
                    usb: current.usb,
                    negotiates: current.negotiates,
                    name: current.name
                )
            }
        }
        let rate = try commitSampleRate(preferred, session: session, negotiates: current.negotiates, resetFirst: alreadyActive)
        var device = Self.device(from: session)
        if rate > 0 { device.rate = rate }
        return RouteSample(rate: device.rate, usb: device.usb, negotiates: device.negotiates, name: device.name)
    }

    private func commitSampleRate(_ preferred: Double, session: AVAudioSession, negotiates: Bool, resetFirst: Bool) throws -> Double {
        if resetFirst {
            try? session.setActive(false, options: [.notifyOthersOnDeactivation])
        }
        try session.setPreferredSampleRate(preferred)
        try? session.setPreferredOutputNumberOfChannels(2)
        try? session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true)
        lock.lock()
        sessionActive = true
        lock.unlock()
        guard negotiates else { return session.sampleRate }
        return waitForRate(preferred, session: session)
    }

    /// The DX5 keeps reporting the previous rate until its USB input finishes switching.
    private func waitForRate(_ preferred: Double, session: AVAudioSession) -> Double {
        func poll(for seconds: TimeInterval) -> Double {
            let deadline = Date().addingTimeInterval(seconds)
            var latest = session.sampleRate
            while Date() < deadline {
                latest = session.sampleRate
                if rateMatches(preferred, latest) { return latest }
                Thread.sleep(forTimeInterval: 0.05)
            }
            return latest
        }
        let first = poll(for: 0.75)
        if rateMatches(preferred, first) { return first }
        try? session.setPreferredSampleRate(preferred)
        return poll(for: 0.6)
    }

    /// Session readback can stay on the previous rate after the DAC has already locked.
    private func confirmHardwareRate(_ preferred: Double) -> Double? {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_RemoteIO,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else { return nil }
        var created: AudioComponentInstance?
        guard AudioComponentInstanceNew(component, &created) == noErr, let unit = created else { return nil }
        defer {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        var stream = AudioStreamBasicDescription(
            mSampleRate: preferred,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        guard AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            0,
            &stream,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        ) == noErr else { return nil }
        guard AudioUnitInitialize(unit) == noErr, AudioOutputUnitStart(unit) == noErr else { return nil }
        Thread.sleep(forTimeInterval: 0.5)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioUnitGetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Output,
            0,
            &format,
            &size
        ) == noErr, format.mSampleRate > 0 else { return nil }
        return format.mSampleRate
    }

    private static func device(from session: AVAudioSession) -> OutputDevice {
        let outputs = session.currentRoute.outputs
        let port = outputs.max { classify($0.portType).rank < classify($1.portType).rank }
        let info = port.map { classify($0.portType) } ?? (kind: "Built-in", negotiates: false, usb: false, rank: 0)
        let portName = port?.portName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let other = port.map(Self.isOtherEndpoint) ?? false
        return OutputDevice(
            name: portName.isEmpty ? info.kind : portName,
            kind: info.kind,
            usb: info.usb,
            negotiates: info.negotiates,
            rate: session.sampleRate,
            routeWarning: other
                ? "iOS has this DAC set to Other Device, so it sends no audio. In Settings, open Sounds & Haptics, Headphone Safety, USB Audio Accessories, and turn on Connected to Headphones."
                : ""
        )
    }

    private static func isOtherEndpoint(_ port: AVAudioSessionPortDescription) -> Bool {
        if port.portType.rawValue.caseInsensitiveCompare("Other") == .orderedSame { return true }
        let names = [port.selectedDataSource?.dataSourceName].compactMap { $0 } + (port.dataSources ?? []).map(\.dataSourceName)
        return names.contains { $0.caseInsensitiveCompare("Other") == .orderedSame || $0.localizedCaseInsensitiveContains("Other Device") }
    }

    /// Headphones covers USB-C DACs that iOS does not label as USB audio. Those still get asked for the file rate.
    private static func classify(_ port: AVAudioSession.Port) -> (kind: String, negotiates: Bool, usb: Bool, rank: Int) {
        switch port {
        case .usbAudio:
            return ("USB DAC", true, true, 4)
        case .headphones, .lineOut:
            return ("Headphones", true, false, 3)
        case .HDMI:
            return ("HDMI", true, false, 3)
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            return ("Bluetooth", false, false, 1)
        case .builtInSpeaker, .builtInReceiver:
            return ("Built-in", false, false, 0)
        case .airPlay:
            return ("AirPlay", false, false, 1)
        case .carAudio:
            return ("Car", false, false, 1)
        default:
            return ("External", true, false, 2)
        }
    }

    private func ensureDACStorage() {
        if dacInterleaved == nil {
            dacInterleaved = .allocate(capacity: dacCapacity * 2)
            dacLeft = .allocate(capacity: dacCapacity)
            dacRight = .allocate(capacity: dacCapacity)
        }
    }

    private func prepareUnit(rate: Double, integer: Bool, planar: Bool = false) throws {
        disposeUnit()
        if planar { ensureDACStorage() }
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_RemoteIO,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &desc) else {
            throw AudioFailure(message: "Remote I/O is unavailable")
        }
        var created: AudioComponentInstance?
        let made = AudioComponentInstanceNew(component, &created)
        guard made == noErr, let created else {
            throw AudioFailure(message: "Couldn't open the audio output (\(made))")
        }
        let flags: AudioFormatFlags = integer
            ? (kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | (planar ? kAudioFormatFlagIsNonInterleaved : 0))
            : (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked)
        let bytes: UInt32 = planar ? 4 : 8
        var stream = AudioStreamBasicDescription(
            mSampleRate: rate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: flags,
            mBytesPerPacket: bytes,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytes,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var status = AudioUnitSetProperty(
            created,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            0,
            &stream,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        if status != noErr && planar {
            AudioComponentInstanceDispose(created)
            try prepareUnit(rate: rate, integer: true, planar: false)
            return
        }
        if status != noErr {
            AudioComponentInstanceDispose(created)
            throw AudioFailure(message: "The output refused \(formatHz(rate)) \(integer ? "integer" : "float") PCM (\(status))")
        }
        var callback = AURenderCallbackStruct(
            inputProc: geosminRenderCallback,
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        status = AudioUnitSetProperty(
            created,
            kAudioUnitProperty_SetRenderCallback,
            kAudioUnitScope_Input,
            0,
            &callback,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )
        guard status == noErr else {
            AudioComponentInstanceDispose(created)
            throw AudioFailure(message: "Couldn't set the render callback (\(status))")
        }
        status = AudioUnitInitialize(created)
        guard status == noErr else {
            AudioComponentInstanceDispose(created)
            throw AudioFailure(message: "Couldn't initialize audio (\(status))")
        }
        unit = created
    }

    private func disposeUnit() {
        if let unit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        unit = nil
    }
}

private enum Pull {
    case pcm(ResamplingPull)
    case dop(DSDByteSource)
}
#endif
