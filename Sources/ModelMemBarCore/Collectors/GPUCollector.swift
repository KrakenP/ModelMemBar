import Foundation
import IOKit

public protocol GPUCollecting: Sendable {
    func collect() -> GPUSnapshot?
}

public struct IOKitGPUCollector: GPUCollecting {
    public init() {}

    public func collect() -> GPUSnapshot? {
        // Apple Silicon exposes GPU performance statistics on IOAccelerator / AGXAccelerator
        // without requiring elevated privileges.
        for className in ["IOAccelerator", "AGXAccelerator"] {
            if let snapshot = readStats(matchingClass: className), snapshot.hasAnyMetric {
                return snapshot
            }
        }
        return nil
    }

    private func readStats(matchingClass className: String) -> GPUSnapshot? {
        guard let matching = IOServiceMatching(className) else {
            return nil
        }

        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var bestDeviceUtil: Int?
        var bestRendererUtil: Int?
        var bestTilerUtil: Int?
        var bestInUseMem: UInt64?
        var bestAllocMem: UInt64?

        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }

            var unmanagedProps: Unmanaged<CFMutableDictionary>?
            let propKR = IORegistryEntryCreateCFProperties(entry, &unmanagedProps, kCFAllocatorDefault, 0)
            guard propKR == KERN_SUCCESS,
                  let dict = unmanagedProps?.takeRetainedValue() as? [String: Any],
                  let stats = dict["PerformanceStatistics"] as? [String: Any]
            else {
                continue
            }

            if let val = intValue(stats["Device Utilization %"]) {
                bestDeviceUtil = max(bestDeviceUtil ?? 0, val)
            }
            if let val = intValue(stats["Renderer Utilization %"]) {
                bestRendererUtil = max(bestRendererUtil ?? 0, val)
            }
            if let val = intValue(stats["Tiler Utilization %"]) {
                bestTilerUtil = max(bestTilerUtil ?? 0, val)
            }
            if let val = uint64Value(stats["In use system memory"]) {
                bestInUseMem = max(bestInUseMem ?? 0, val)
            }
            if let val = uint64Value(stats["Alloc system memory"]) {
                bestAllocMem = max(bestAllocMem ?? 0, val)
            }
        }

        let snapshot = GPUSnapshot(
            deviceUtilizationPercent: bestDeviceUtil,
            rendererUtilizationPercent: bestRendererUtil,
            tilerUtilizationPercent: bestTilerUtil,
            inUseSystemMemoryBytes: bestInUseMem,
            allocatedSystemMemoryBytes: bestAllocMem
        )
        return snapshot.hasAnyMetric ? snapshot : nil
    }

    private func intValue(_ any: Any?) -> Int? {
        if let n = any as? NSNumber {
            return n.intValue
        }
        return nil
    }

    private func uint64Value(_ any: Any?) -> UInt64? {
        if let n = any as? NSNumber {
            return n.uint64Value
        }
        return nil
    }
}
