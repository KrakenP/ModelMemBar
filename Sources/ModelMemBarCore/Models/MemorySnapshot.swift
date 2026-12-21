import Foundation

public enum MemoryPressureLevel: String, Sendable, Codable, Equatable {
    case normal
    case warning
    case critical

    public var label: String {
        switch self {
        case .normal: return "正常"
        case .warning: return "偏高"
        case .critical: return "紧张"
        }
    }
}

public struct SwapUsage: Sendable, Codable, Equatable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let freeBytes: UInt64
    public let encrypted: Bool

    public init(totalBytes: UInt64, usedBytes: UInt64, freeBytes: UInt64, encrypted: Bool) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.freeBytes = freeBytes
        self.encrypted = encrypted
    }

    public static let zero = SwapUsage(totalBytes: 0, usedBytes: 0, freeBytes: 0, encrypted: false)
}

public struct SystemMemorySnapshot: Sendable, Codable, Equatable {
    public let totalBytes: UInt64
    /// Activity Monitor "Memory Used" = App Memory + Wired + Compressed
    public let usedBytes: UInt64
    /// Anonymous non-purgeable pages (Activity Monitor "App Memory")
    public let appBytes: UInt64
    /// Active pages from vm_statistics64
    public let activeBytes: UInt64
    /// Inactive pages from vm_statistics64
    public let inactiveBytes: UInt64
    /// Wired down kernel / GPU locked pages
    public let wiredBytes: UInt64
    /// Physical RAM occupied by compressor
    public let compressedBytes: UInt64
    /// File-backed + purgeable cache (Activity Monitor "Cached Files")
    public let cachedBytes: UInt64
    /// Immediately free pages
    public let freeBytes: UInt64
    /// Reclaimable + free headroom (Total - Used)
    public let availableBytes: UInt64
    public let swap: SwapUsage
    public let pressureLevel: MemoryPressureLevel
    /// Kernel memorystatus free percentage (0-100), if available
    public let memoryFreePercent: Int?
    public let pageSize: UInt64

    public init(
        totalBytes: UInt64,
        usedBytes: UInt64,
        appBytes: UInt64,
        activeBytes: UInt64,
        inactiveBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        cachedBytes: UInt64,
        freeBytes: UInt64,
        availableBytes: UInt64,
        swap: SwapUsage,
        pressureLevel: MemoryPressureLevel,
        memoryFreePercent: Int?,
        pageSize: UInt64
    ) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.appBytes = appBytes
        self.activeBytes = activeBytes
        self.inactiveBytes = inactiveBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedBytes = cachedBytes
        self.freeBytes = freeBytes
        self.availableBytes = availableBytes
        self.swap = swap
        self.pressureLevel = pressureLevel
        self.memoryFreePercent = memoryFreePercent
        self.pageSize = pageSize
    }

    public var usedRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, Double(usedBytes) / Double(totalBytes))
    }
}

public struct GPUSnapshot: Sendable, Codable, Equatable {
    public let deviceUtilizationPercent: Int?
    public let rendererUtilizationPercent: Int?
    public let tilerUtilizationPercent: Int?
    public let inUseSystemMemoryBytes: UInt64?
    public let allocatedSystemMemoryBytes: UInt64?

    public init(
        deviceUtilizationPercent: Int? = nil,
        rendererUtilizationPercent: Int? = nil,
        tilerUtilizationPercent: Int? = nil,
        inUseSystemMemoryBytes: UInt64? = nil,
        allocatedSystemMemoryBytes: UInt64? = nil
    ) {
        self.deviceUtilizationPercent = deviceUtilizationPercent
        self.rendererUtilizationPercent = rendererUtilizationPercent
        self.tilerUtilizationPercent = tilerUtilizationPercent
        self.inUseSystemMemoryBytes = inUseSystemMemoryBytes
        self.allocatedSystemMemoryBytes = allocatedSystemMemoryBytes
    }

    public var primaryUtilizationPercent: Int? {
        deviceUtilizationPercent ?? rendererUtilizationPercent
    }

    public var hasAnyMetric: Bool {
        deviceUtilizationPercent != nil
            || rendererUtilizationPercent != nil
            || inUseSystemMemoryBytes != nil
            || allocatedSystemMemoryBytes != nil
    }
}

public enum ByteFormatter {
    private static let gib: Double = 1024.0 * 1024.0 * 1024.0
    private static let mib: Double = 1024.0 * 1024.0

    public static func formatGB(_ bytes: UInt64, decimals: Int = 1) -> String {
        let value = Double(bytes) / gib
        return String(format: "%.\(decimals)f GB", value)
    }

    public static func formatCompactGB(_ bytes: UInt64) -> String {
        let value = Double(bytes) / gib
        if value >= 100 {
            return String(format: "%.0f", value)
        }
        return String(format: "%.1f", value)
    }

    public static func formatAuto(_ bytes: UInt64) -> String {
        if bytes >= UInt64(gib) {
            return String(format: "%.2f GB", Double(bytes) / gib)
        }
        if bytes >= UInt64(mib) {
            return String(format: "%.0f MB", Double(bytes) / mib)
        }
        return String(format: "%.0f KB", Double(bytes) / 1024.0)
    }

    public static func formatPercent(_ ratio: Double) -> String {
        String(format: "%.1f%%", ratio * 100.0)
    }
}
