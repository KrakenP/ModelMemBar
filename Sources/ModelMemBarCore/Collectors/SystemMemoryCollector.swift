import Darwin
import Foundation

public protocol SystemMemoryCollecting: Sendable {
    func collect() -> SystemMemorySnapshot
}

public struct MachSystemMemoryCollector: SystemMemoryCollecting {
    public init() {}

    public func collect() -> SystemMemorySnapshot {
        let totalBytes = Self.readTotalMemoryBytes()
        let pageSize = Self.readPageSize()
        let vmStat = Self.readVMStatistics64()
        let swap = Self.readSwapUsage()
        let freePercent = Self.readInt32Sysctl("kern.memorystatus_level").map { max(0, min(100, Int($0))) }

        let internalPages = UInt64(vmStat.internal_page_count)
        let purgeablePages = UInt64(vmStat.purgeable_count)
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0
        let wiredPages = UInt64(vmStat.wire_count)
        let compressedPages = UInt64(vmStat.compressor_page_count)
        let externalPages = UInt64(vmStat.external_page_count)
        let activePages = UInt64(vmStat.active_count)
        let inactivePages = UInt64(vmStat.inactive_count)
        let freePages = UInt64(vmStat.free_count)

        let appBytes = appPages &* pageSize
        let wiredBytes = wiredPages &* pageSize
        let compressedBytes = compressedPages &* pageSize
        let cachedBytes = (externalPages &+ purgeablePages) &* pageSize
        let activeBytes = activePages &* pageSize
        let inactiveBytes = inactivePages &* pageSize
        let freeBytes = freePages &* pageSize

        let rawUsed = appBytes &+ wiredBytes &+ compressedBytes
        let usedBytes = totalBytes > 0 ? min(totalBytes, rawUsed) : rawUsed
        let availableBytes = totalBytes > usedBytes ? (totalBytes - usedBytes) : 0

        let pressureLevel = Self.readPressureLevel(
            usedBytes: usedBytes,
            totalBytes: totalBytes,
            freePercent: freePercent
        )

        return SystemMemorySnapshot(
            totalBytes: totalBytes,
            usedBytes: usedBytes,
            appBytes: appBytes,
            activeBytes: activeBytes,
            inactiveBytes: inactiveBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            cachedBytes: cachedBytes,
            freeBytes: freeBytes,
            availableBytes: availableBytes,
            swap: swap,
            pressureLevel: pressureLevel,
            memoryFreePercent: freePercent,
            pageSize: pageSize
        )
    }

    private static func readTotalMemoryBytes() -> UInt64 {
        var memSize: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        let status = sysctlbyname("hw.memsize", &memSize, &size, nil, 0)
        return status == 0 ? memSize : ProcessInfo.processInfo.physicalMemory
    }

    private static func readPageSize() -> UInt64 {
        var pageSize: vm_size_t = 0
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        if host_page_size(host, &pageSize) == KERN_SUCCESS, pageSize > 0 {
            return UInt64(pageSize)
        }
        return UInt64(max(4096, getpagesize()))
    }

    private static func readVMStatistics64() -> vm_statistics64 {
        var vmStat = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        let result = withUnsafeMutablePointer(to: &vmStat) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(host, HOST_VM_INFO64, intPtr, &count)
            }
        }
        if result != KERN_SUCCESS {
            return vm_statistics64()
        }
        return vmStat
    }

    private static func readSwapUsage() -> SwapUsage {
        var xsw = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let status = sysctlbyname("vm.swapusage", &xsw, &size, nil, 0)
        guard status == 0 else {
            return .zero
        }
        return SwapUsage(
            totalBytes: xsw.xsu_total,
            usedBytes: xsw.xsu_used,
            freeBytes: xsw.xsu_avail,
            encrypted: xsw.xsu_encrypted != 0
        )
    }

    private static func readInt32Sysctl(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let status = sysctlbyname(name, &value, &size, nil, 0)
        return status == 0 ? value : nil
    }

    private static func readPressureLevel(
        usedBytes: UInt64,
        totalBytes: UInt64,
        freePercent: Int?
    ) -> MemoryPressureLevel {
        if let level = readInt32Sysctl("kern.memorystatus_vm_pressure_level") {
            switch level {
            case 4...:
                return .critical
            case 2, 3:
                return .warning
            default:
                return .normal
            }
        }
        if let freePercent {
            if freePercent <= 15 { return .critical }
            if freePercent <= 30 { return .warning }
            return .normal
        }
        guard totalBytes > 0 else { return .normal }
        let ratio = Double(usedBytes) / Double(totalBytes)
        if ratio >= 0.85 { return .critical }
        if ratio >= 0.72 { return .warning }
        return .normal
    }
}
