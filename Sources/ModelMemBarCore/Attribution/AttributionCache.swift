import Foundation

public final class AttributionCache: @unchecked Sendable {
    private struct Entry {
        let attribution: ModelAttribution
        let footprintBytes: UInt64
        let cachedAt: Date
    }

    private let lock = NSLock()
    private var entries: [ProcessCacheKey: Entry] = [:]
    public let ttlSeconds: TimeInterval
    public let footprintDeltaToleranceBytes: UInt64

    public init(
        ttlSeconds: TimeInterval = 30,
        footprintDeltaToleranceBytes: UInt64 = 64 * 1024 * 1024
    ) {
        self.ttlSeconds = ttlSeconds
        self.footprintDeltaToleranceBytes = footprintDeltaToleranceBytes
    }

    public func lookup(
        key: ProcessCacheKey,
        currentFootprintBytes: UInt64,
        now: Date = Date()
    ) -> ModelAttribution? {
        lock.lock()
        defer { lock.unlock() }

        guard let entry = entries[key] else { return nil }
        if now.timeIntervalSince(entry.cachedAt) > ttlSeconds {
            entries.removeValue(forKey: key)
            return nil
        }

        let delta = currentFootprintBytes >= entry.footprintBytes
            ? (currentFootprintBytes - entry.footprintBytes)
            : (entry.footprintBytes - currentFootprintBytes)

        if delta > footprintDeltaToleranceBytes {
            entries.removeValue(forKey: key)
            return nil
        }

        return entry.attribution
    }

    public func store(
        key: ProcessCacheKey,
        attribution: ModelAttribution,
        footprintBytes: UInt64,
        now: Date = Date()
    ) {
        lock.lock()
        defer { lock.unlock() }
        entries[key] = Entry(
            attribution: attribution,
            footprintBytes: footprintBytes,
            cachedAt: now
        )
    }

    public func prune(activeKeys: Set<ProcessCacheKey>) {
        lock.lock()
        defer { lock.unlock() }
        entries = entries.filter { activeKeys.contains($0.key) }
    }

    public func invalidateAll() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
    }
}
