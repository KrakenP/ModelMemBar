import Darwin
import Foundation

public struct ProcessCollectionResult: Sendable {
    public let processes: [ProcessRecord]
    public let totalScanned: Int
    public let skippedPermissionDenied: Int

    public init(processes: [ProcessRecord], totalScanned: Int, skippedPermissionDenied: Int) {
        self.processes = processes
        self.totalScanned = totalScanned
        self.skippedPermissionDenied = skippedPermissionDenied
    }
}

public protocol ProcessCollecting: Sendable {
    func collect(totalMemoryBytes: UInt64) -> ProcessCollectionResult
}

public final class DarwinProcessCollector: ProcessCollecting, @unchecked Sendable {
    private struct CPUSample {
        let cpuNanoseconds: UInt64
        let timestampNanoseconds: UInt64
    }

    private let lock = NSLock()
    private var previousCPUSamples: [ProcessCacheKey: CPUSample] = [:]
    private let timebaseNumer: UInt64
    private let timebaseDenom: UInt64

    public init() {
        var info = mach_timebase_info_data_t(numer: 1, denom: 1)
        mach_timebase_info(&info)
        self.timebaseNumer = UInt64(max(1, info.numer))
        self.timebaseDenom = UInt64(max(1, info.denom))
    }

    public func collect(totalMemoryBytes: UInt64) -> ProcessCollectionResult {
        let pids = listAllPIDs()
        let nowNs = DispatchTime.now().uptimeNanoseconds

        var records: [ProcessRecord] = []
        records.reserveCapacity(min(pids.count, 512))

        var skippedEPERM = 0
        var nextCPUSamples: [ProcessCacheKey: CPUSample] = [:]
        nextCPUSamples.reserveCapacity(pids.count)

        lock.lock()
        let oldSamples = previousCPUSamples
        lock.unlock()

        for pid in pids where pid > 0 {
            var rusage = rusage_info_v4()
            let rusageStatus = withUnsafeMutablePointer(to: &rusage) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rusagePtr in
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, rusagePtr)
                }
            }

            guard rusageStatus == 0 else {
                if errno == EPERM || errno == EACCES {
                    skippedEPERM += 1
                }
                continue
            }

            let physFootprint = rusage.ri_phys_footprint
            let resident = rusage.ri_resident_size
            guard physFootprint > 0 || resident > 0 else {
                continue
            }

            var bsdInfo = proc_bsdinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
            let bsdRet = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize)

            let ppid = bsdRet == bsdSize ? Int32(bsdInfo.pbi_ppid) : 0
            let uid = bsdRet == bsdSize ? bsdInfo.pbi_uid : 0
            let startEpoch = bsdRet == bsdSize ? Int64(bsdInfo.pbi_start_tvsec) : 0

            let execPath = readExecutablePath(pid: pid)
            let commName = bsdRet == bsdSize ? extractCommName(from: bsdInfo) : ""
            let displayName = resolveProcessName(execPath: execPath, commName: commName, pid: pid)

            let cacheKey = ProcessCacheKey(pid: pid, startTimeEpoch: startEpoch)
            let totalCPUTicks = rusage.ri_user_time &+ rusage.ri_system_time
            let totalCPUNs = machTicksToNanoseconds(totalCPUTicks)
            nextCPUSamples[cacheKey] = CPUSample(cpuNanoseconds: totalCPUNs, timestampNanoseconds: nowNs)

            var cpuPercent: Double?
            if let prev = oldSamples[cacheKey], nowNs > prev.timestampNanoseconds, totalCPUNs >= prev.cpuNanoseconds {
                let deltaCPU = Double(totalCPUNs - prev.cpuNanoseconds)
                let deltaWall = Double(nowNs - prev.timestampNanoseconds)
                if deltaWall > 50_000_000 { // > 50ms window
                    cpuPercent = (deltaCPU / deltaWall) * 100.0
                }
            }

            let effectiveMem = physFootprint > 0 ? physFootprint : resident
            let memRatio = totalMemoryBytes > 0 ? Double(effectiveMem) / Double(totalMemoryBytes) : 0
            let aiCategory = AIRuntimeClassifier.classify(name: displayName, executablePath: execPath)

            records.append(
                ProcessRecord(
                    pid: pid,
                    ppid: ppid,
                    uid: uid,
                    name: displayName,
                    executablePath: execPath,
                    startTimeEpoch: startEpoch,
                    physFootprintBytes: effectiveMem,
                    residentBytes: resident,
                    memoryRatio: memRatio,
                    cpuPercent: cpuPercent,
                    aiCategory: aiCategory
                )
            )
        }

        lock.lock()
        previousCPUSamples = nextCPUSamples
        lock.unlock()

        records.sort { lhs, rhs in
            if lhs.physFootprintBytes != rhs.physFootprintBytes {
                return lhs.physFootprintBytes > rhs.physFootprintBytes
            }
            return lhs.pid < rhs.pid
        }

        return ProcessCollectionResult(
            processes: records,
            totalScanned: pids.count,
            skippedPermissionDenied: skippedEPERM
        )
    }

    private func listAllPIDs() -> [Int32] {
        let initialBytes = proc_listallpids(nil, 0)
        guard initialBytes > 0 else { return [] }
        let capacity = Int(initialBytes) + 64
        var pids = [Int32](repeating: 0, count: capacity)
        let actualCount = pids.withUnsafeMutableBufferPointer { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count * MemoryLayout<Int32>.size))
        }
        guard actualCount > 0 else { return [] }
        return Array(pids.prefix(Int(actualCount)))
    }

    private func readExecutablePath(pid: Int32) -> String {
        let maxSize = 4 * Int(MAXPATHLEN)
        var buffer = [UInt8](repeating: 0, count: maxSize)
        let ret = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard ret > 0 else { return "" }
        let len = buffer.firstIndex(of: 0) ?? Int(ret)
        return String(decoding: buffer.prefix(len), as: UTF8.self)
    }

    private func extractCommName(from bsdInfo: proc_bsdinfo) -> String {
        var copy = bsdInfo.pbi_name
        let fromName = withUnsafePointer(to: &copy) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(2 * MAXCOMLEN)) { cStr in
                String(cString: cStr)
            }
        }
        if !fromName.isEmpty {
            return fromName
        }
        var comm = bsdInfo.pbi_comm
        return withUnsafePointer(to: &comm) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { cStr in
                String(cString: cStr)
            }
        }
    }

    private func resolveProcessName(execPath: String, commName: String, pid: Int32) -> String {
        if !execPath.isEmpty {
            let base = URL(fileURLWithPath: execPath).lastPathComponent
            if !base.isEmpty {
                return base
            }
        }
        if !commName.isEmpty {
            return commName
        }
        return "PID \(pid)"
    }

    private func machTicksToNanoseconds(_ ticks: UInt64) -> UInt64 {
        let (high, low) = ticks.multipliedFullWidth(by: timebaseNumer)
        if high == 0 {
            return low / timebaseDenom
        }
        // Fallback safe double math for huge uptime ticks
        return UInt64((Double(ticks) * Double(timebaseNumer)) / Double(timebaseDenom))
    }
}
