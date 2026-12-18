import Foundation

/// Lock-free single-word load/store for the ring indices: the decode thread
/// writes, the render callback reads, and neither takes a lock. The audio
/// thread must never block on a mutex - NSLock has no priority inheritance,
/// so a preempted holder would stall the render callback and glitch the DAC.
enum RingAtomic {
    static func load(_ pointer: UnsafeMutablePointer<Int64>) -> Int64 {
        OSAtomicAdd64(0, pointer)
    }

    static func store(_ value: Int64, to pointer: UnsafeMutablePointer<Int64>) {
        OSAtomicCompareAndSwap64Barrier(pointer.pointee, value, pointer)
    }

    /// Compare-and-swap publish for the producer's write index: fails (and
    /// the caller drops the chunk) only if a reset() landed underneath a
    /// zombie producer.
    static func cas(_ pointer: UnsafeMutablePointer<Int64>, expected: Int64, desired: Int64) -> Bool {
        OSAtomicCompareAndSwap64Barrier(expected, desired, pointer)
    }
}

/// Lock-free byte ring between the decode thread (producer) and the render
/// callback (consumer).
///
/// The data path takes no locks: monotonically increasing single-word
/// indices in a heap state block. `writeIndex` is only ever stored by the
/// producer, `readIndex` only by the consumer, so the two never contend; a
/// producer store is a single CAS, which fails - and drops the chunk - only
/// if `reset()` landed underneath a zombie producer. Capacity is rounded up
/// to a power of two so index wrapping is a mask.
///
/// Two control operations replace the old whole-ring mutex:
///
/// - `discardBuffered()` (seek): the caller must exclude the producer - on
///   this engine performSeek runs on the decode thread itself, the only
///   producer. The write position is snapshotted into `clearBase` and the
///   epoch bumps; the consumer adopts the snapshot on its next callback.
///   Bytes buffered before the snapshot are dropped, bytes the producer
///   writes after it are kept - no duplication, no loss, and the callback
///   never blocks. At worst one in-flight callback still hears pre-seek
///   audio.
/// - `reset()` (halt): the caller guarantees quiescence - the output unit is
///   stopped and the decode thread has been joined - so every index can be
///   zeroed directly. The epoch still bumps, which self-heals a stray
///   consumer store from an in-flight callback of the dead session.
final class ByteRing: @unchecked Sendable {
    // Heap state block: [write, read, clearBase, clearEpoch, localEpoch].
    private static let idxWrite = 0
    private static let idxRead = 1
    private static let idxBase = 2
    private static let idxEpoch = 3
    private static let idxLocalEpoch = 4

    private let storage: UnsafeMutableRawPointer
    let capacity: Int
    private let state: UnsafeMutablePointer<Int64>

    init(bytes: Int) {
        var size = 1
        while size < max(bytes, 64) { size <<= 1 }
        capacity = size
        storage = .allocate(byteCount: size, alignment: 16)
        memset(storage, 0, size)
        state = .allocate(capacity: 5)
        for i in 0..<5 { state.advanced(by: i).initialize(to: 0) }
    }

    deinit {
        for i in 0..<5 { state.advanced(by: i).deinitialize(count: 1) }
        state.deallocate()
        storage.deallocate()
    }

    private var writeIndex: Int64 {
        RingAtomic.load(state.advanced(by: Self.idxWrite))
    }
    private var readIndex: Int64 {
        RingAtomic.load(state.advanced(by: Self.idxRead))
    }

    /// Bytes buffered right now. Across a discard this can transiently
    /// include pre-discard bytes the consumer has not resynced past; every
    /// caller treats it as advisory (prebuffer wait, headroom check).
    var available: Int {
        Int(writeIndex - readIndex)
    }

    /// Bytes the consumer could accept right now. Computed from the
    /// consumer's current snapshot, so it is conservative: space claimed by
    /// the producer can never overlap what the consumer is about to read.
    var free: Int {
        capacity - available - 1
    }

    func write(_ ptr: UnsafePointer<UInt8>, count: Int) -> Int {
        let want = Int64(count)
        guard want > 0 else { return 0 }
        let w = writeIndex
        let freeSpace = Int64(capacity) - (w - readIndex)
        guard freeSpace > 0 else { return 0 }
        let n = Int(min(freeSpace, want))
        let mask = Int64(capacity - 1)
        let start = Int(w & mask)
        let first = min(n, capacity - start)
        memcpy(storage.advanced(by: start), ptr, first)
        if n > first {
            memcpy(storage, ptr.advanced(by: first), n - first)
        }
        // Publish after the copy. A failed CAS means reset() landed under
        // this write - the chunk belonged to a dead session, so drop it
        // instead of resurrecting the pre-reset index.
        guard RingAtomic.cas(state.advanced(by: Self.idxWrite), expected: w, desired: w + Int64(n)) else {
            return 0
        }
        return n
    }

    func read(_ ptr: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        resyncIfNeeded()
        let r = readIndex
        let w = writeIndex
        let buffered = w - r
        guard count > 0, buffered > 0 else { return 0 }
        let n = Int(min(Int64(count), buffered))
        let mask = Int64(capacity - 1)
        let start = Int(r & mask)
        let first = min(n, capacity - start)
        memcpy(ptr, storage.advanced(by: start), first)
        if n > first {
            memcpy(ptr.advanced(by: first), storage, n - first)
        }
        RingAtomic.store(r + Int64(n), to: state.advanced(by: Self.idxRead))
        return n
    }

    /// Seek path. Requires the producer to be excluded by the caller.
    func discardBuffered() {
        let w = writeIndex
        // Base before epoch: the consumer reads the epoch, then the base.
        RingAtomic.store(w, to: state.advanced(by: Self.idxBase))
        RingAtomic.store(RingAtomic.load(state.advanced(by: Self.idxEpoch)) + 1, to: state.advanced(by: Self.idxEpoch))
    }

    /// Halt path. Requires both sides quiescent (see class docs).
    func reset() {
        RingAtomic.store(0, to: state.advanced(by: Self.idxWrite))
        RingAtomic.store(0, to: state.advanced(by: Self.idxRead))
        RingAtomic.store(0, to: state.advanced(by: Self.idxBase))
        RingAtomic.store(RingAtomic.load(state.advanced(by: Self.idxEpoch)) + 1, to: state.advanced(by: Self.idxEpoch))
    }

    /// Consumer-side adoption of the latest discard/reset snapshot. Only the
    /// render callback calls this (through `read`), so `localEpoch` is
    /// consumer-private state.
    private func resyncIfNeeded() {
        let epoch = RingAtomic.load(state.advanced(by: Self.idxEpoch))
        guard epoch != RingAtomic.load(state.advanced(by: Self.idxLocalEpoch)) else { return }
        RingAtomic.store(epoch, to: state.advanced(by: Self.idxLocalEpoch))
        RingAtomic.store(RingAtomic.load(state.advanced(by: Self.idxBase)), to: state.advanced(by: Self.idxRead))
    }
}