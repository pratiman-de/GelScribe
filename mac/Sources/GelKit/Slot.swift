import Foundation

/// Room for something big that can be made again exactly as it was (a gel's pixels as floating-point numbers take four bytes each): made
/// when it is asked for, and let go once nobody has asked for `Slots.keep` seconds. A 12-megapixel scan needs half a dozen of these at
/// some time, and none of them while it is only looked at.
final class Slot<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value?
    private var used = 0.0
    private var watched = false
    private let keep: Double

    init(_ value: Value? = nil, keep: Double = Slots.keep) {
        self.keep = keep
        guard let value else { return }
        lock.withLock { self.value = value; touch() }
    }

    /// The value, made now if it isn't there. `make` must give the same value every time. Anyone else asking meanwhile waits for it.
    func get(_ make: () -> Value) -> Value {
        lock.lock(); defer { lock.unlock() }
        let v = value ?? make()
        value = v
        touch()
        return v
    }

    /// Whether the value is there now. For tests.
    var isFull: Bool { lock.withLock { value != nil } }

    /// Lets the value go now. For tests.
    func letGo() { let old = lock.withLock { defer { value = nil }; return value }; withExtendedLifetime(old) {} }

    /// Notes the use, and sees to it that somebody looks later whether it was the last one. (Holding the lock.)
    private func touch() {
        used = ProcessInfo.processInfo.systemUptime
        if !watched { watched = true; look(after: keep) }
    }

    private func look(after seconds: Double) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            var old: Value?   // given back after the lock
            self.lock.withLock {
                let left = self.used + self.keep - ProcessInfo.processInfo.systemUptime
                if left > 0.01 { self.look(after: left) } else { old = self.value; self.value = nil; self.watched = false }
            }
            withExtendedLifetime(old) {}
        }
    }
}

enum Slots {
    /// Seconds a value stays after its last use: long enough that working on a gel (snapping, a slider) doesn't make it again and again.
    static let keep = 4.0
}

/// A yes or no for every pixel, a bit each; one that is no everywhere takes no memory.
public struct PixelMask: RandomAccessCollection, Sendable, Equatable {
    public let count: Int
    private let words: [UInt64]
    /// Whether it is yes anywhere.
    public var any: Bool { !words.isEmpty }

    init(_ yes: [Bool]) {
        count = yes.count
        guard yes.contains(true) else { words = []; return }
        var out = [UInt64](repeating: 0, count: (yes.count + 63) / 64)
        for i in yes.indices where yes[i] { out[i >> 6] |= 1 << UInt64(i & 63) }
        words = out
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { count }
    @inline(__always) public subscript(i: Int) -> Bool { !words.isEmpty && words[i >> 6] >> UInt64(i & 63) & 1 == 1 }
    public func contains(_ v: Bool) -> Bool { v ? any : !words.isEmpty ? !allSatisfy { $0 } : count > 0 }
}
