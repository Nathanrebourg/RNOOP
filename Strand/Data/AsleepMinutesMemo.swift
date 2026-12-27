import Foundation

/// Small thread-safe bounded cache for `SleepView.decodedAsleepMinutes`.
/// Keyed by both the raw JSON string and `effectiveStartTs` so an edited bedtime never reads a stale value.
enum AsleepMinutesMemo {
    private struct Key: Hashable {
        let json: String
        let effectiveStartTs: Int
    }

    private static let maxEntries = 512
    private static let lock = NSLock()
    private static var cache: [Key: Double] = [:]

    static func value(json: String?, effectiveStartTs: Int, compute: () -> Double) -> Double {
        guard let json else { return 0 }
        let key = Key(json: json, effectiveStartTs: effectiveStartTs)
        lock.lock()
        if let cached = cache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let computed = compute()
        lock.lock()
        if cache.count >= maxEntries {
            cache.removeAll(keepingCapacity: true)
        }
        cache[key] = computed
        lock.unlock()
        return computed
    }

    static func clearForTesting() {
        lock.lock()
        cache.removeAll(keepingCapacity: false)
        lock.unlock()
    }
}
