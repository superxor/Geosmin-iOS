import Foundation

final class ByteRing {
    private var storage: [UInt8]
    let capacity: Int
    private var readIndex = 0
    private var writeIndex = 0
    private let lock = NSLock()

    init(bytes: Int) {
        capacity = max(bytes, 64)
        storage = [UInt8](repeating: 0, count: capacity)
    }

    var available: Int {
        lock.lock()
        defer { lock.unlock() }
        return (writeIndex - readIndex + capacity) % capacity
    }

    var free: Int {
        lock.lock()
        defer { lock.unlock() }
        let used = (writeIndex - readIndex + capacity) % capacity
        return capacity - used - 1
    }

    func reset() {
        lock.lock()
        readIndex = 0
        writeIndex = 0
        lock.unlock()
    }

    func write(_ ptr: UnsafePointer<UInt8>, count: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let used = (writeIndex - readIndex + capacity) % capacity
        let n = min(count, max(0, capacity - used - 1))
        storage.withUnsafeMutableBytes { raw in
            let base = raw.bindMemory(to: UInt8.self).baseAddress!
            var remaining = n
            var offset = 0
            while remaining > 0 {
                let chunk = min(remaining, capacity - writeIndex)
                base.advanced(by: writeIndex).update(from: ptr.advanced(by: offset), count: chunk)
                writeIndex += chunk
                if writeIndex == capacity { writeIndex = 0 }
                offset += chunk
                remaining -= chunk
            }
        }
        return n
    }

    func read(_ ptr: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let used = (writeIndex - readIndex + capacity) % capacity
        let n = min(count, used)
        storage.withUnsafeBytes { raw in
            let base = raw.bindMemory(to: UInt8.self).baseAddress!
            var remaining = n
            var offset = 0
            while remaining > 0 {
                let chunk = min(remaining, capacity - readIndex)
                ptr.advanced(by: offset).update(from: base.advanced(by: readIndex), count: chunk)
                readIndex += chunk
                if readIndex == capacity { readIndex = 0 }
                offset += chunk
                remaining -= chunk
            }
        }
        return n
    }
}
