import Darwin
import Foundation

public struct ProcessFileEvidence: Sendable, Equatable {
    public let path: String
    public let fileSizeBytes: UInt64?
    public let isMemoryMapped: Bool

    public init(path: String, fileSizeBytes: UInt64?, isMemoryMapped: Bool) {
        self.path = path
        self.fileSizeBytes = fileSizeBytes
        self.isMemoryMapped = isMemoryMapped
    }
}

public protocol ProcessInspecting: Sendable {
    func readCommandLine(pid: Int32) -> [String]
    func readOpenModelFiles(pid: Int32) -> [ProcessFileEvidence]
    func readMappedModelFiles(pid: Int32) -> [ProcessFileEvidence]
    func readListeningLoopbackPorts(pid: Int32) -> [UInt16]
}

public struct DarwinProcessInspector: ProcessInspecting {
    private static let maxMappedRegions = 2048

    public init() {}

    public func readCommandLine(pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return []
        }

        // Cap at 512 KB to avoid huge env blocks
        let allocSize = min(size, 512 * 1024)
        var buffer = [UInt8](repeating: 0, count: allocSize)
        var actualSize = allocSize
        guard sysctl(&mib, UInt32(mib.count), &buffer, &actualSize, nil, 0) == 0,
              actualSize > MemoryLayout<Int32>.size
        else {
            return []
        }

        return Self.parseProcArgs2(buffer: Array(buffer.prefix(actualSize)))
    }

    /// Pure parser for KERN_PROCARGS2 buffer (unit-testable).
    public static func parseProcArgs2(buffer: [UInt8]) -> [String] {
        guard buffer.count > MemoryLayout<Int32>.size else { return [] }

        let argc: Int32 = buffer.withUnsafeBytes { raw in
            raw.loadUnaligned(as: Int32.self)
        }
        guard argc > 0 && argc < 4096 else { return [] }

        var index = MemoryLayout<Int32>.size
        // 1. Skip exec_path C-string
        while index < buffer.count && buffer[index] != 0 {
            index += 1
        }
        // 2. Skip trailing NUL padding after exec_path
        while index < buffer.count && buffer[index] == 0 {
            index += 1
        }

        // 3. Read exactly `argc` NUL-terminated argument strings (stopping before envp!)
        var args: [String] = []
        args.reserveCapacity(Int(argc))

        for _ in 0..<argc {
            guard index < buffer.count else { break }
            let start = index
            while index < buffer.count && buffer[index] != 0 {
                index += 1
            }
            if let str = String(bytes: buffer[start..<index], encoding: .utf8) {
                args.append(str)
            }
            index += 1 // skip NUL terminator
        }

        return args
    }

    public func readOpenModelFiles(pid: Int32) -> [ProcessFileEvidence] {
        let fds = listFileDescriptors(pid: pid)
        guard !fds.isEmpty else { return [] }

        var seenPaths = Set<String>()
        var results: [ProcessFileEvidence] = []

        for fd in fds where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
            var vnodeInfo = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            let ret = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnodeInfo, size)
            guard ret == size else { continue }

            let path = extractPath(from: vnodeInfo.pvip.vip_path)
            guard !path.isEmpty, seenPaths.insert(path).inserted else { continue }
            guard WeightPathParser.isRelevantModelFilePath(path) else { continue }

            let fileSize = fileSizeOnDisk(path: path)
            results.append(ProcessFileEvidence(path: path, fileSizeBytes: fileSize, isMemoryMapped: false))
        }

        return results
    }

    public func readMappedModelFiles(pid: Int32) -> [ProcessFileEvidence] {
        var address: UInt64 = 0
        var seenPaths = Set<String>()
        var results: [ProcessFileEvidence] = []
        let regionSize = Int32(MemoryLayout<proc_regionwithpathinfo>.size)

        for _ in 0..<Self.maxMappedRegions {
            var region = proc_regionwithpathinfo()
            let ret = proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, address, &region, regionSize)
            guard ret == regionSize else { break }

            let path = extractPath(from: region.prp_vip.vip_path)
            if !path.isEmpty,
               WeightPathParser.isRelevantModelFilePath(path),
               seenPaths.insert(path).inserted
            {
                let fileSize = fileSizeOnDisk(path: path)
                results.append(ProcessFileEvidence(path: path, fileSizeBytes: fileSize, isMemoryMapped: true))
            }

            let regionStart = region.prp_prinfo.pri_address
            let regionLen = region.prp_prinfo.pri_size
            guard regionLen > 0 else { break }
            let (nextAddress, overflow) = regionStart.addingReportingOverflow(regionLen)
            if overflow || nextAddress <= address {
                break
            }
            address = nextAddress
        }

        return results
    }

    public func readListeningLoopbackPorts(pid: Int32) -> [UInt16] {
        let fds = listFileDescriptors(pid: pid)
        guard !fds.isEmpty else { return [] }

        var ports = Set<UInt16>()
        let sockSize = Int32(MemoryLayout<socket_fdinfo>.size)

        for fd in fds where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var sockInfo = socket_fdinfo()
            let ret = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &sockInfo, sockSize)
            guard ret == sockSize else { continue }

            let family = sockInfo.psi.soi_family
            guard family == AF_INET || family == AF_INET6 else { continue }
            guard sockInfo.psi.soi_kind == SOCKINFO_TCP else { continue }

            let tcp = sockInfo.psi.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }

            let rawPort = UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)
            let hostPort = UInt16(bigEndian: rawPort)
            guard hostPort > 0 else { continue }

            if isLoopbackOrWildcard(family: family, inSock: tcp.tcpsi_ini) {
                ports.insert(hostPort)
            }
        }

        return ports.sorted()
    }

    private func listFileDescriptors(pid: Int32) -> [proc_fdinfo] {
        let bufferSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard bufferSize > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        let count = Int(bufferSize) / stride
        guard count > 0 else { return [] }

        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
        let actualBytes = fds.withUnsafeMutableBufferPointer { buf in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buf.baseAddress, bufferSize)
        }
        guard actualBytes > 0 else { return [] }
        let actualCount = min(count, Int(actualBytes) / stride)
        return Array(fds.prefix(actualCount))
    }

    private func extractPath<T>(from tuple: T) -> String {
        var copy = tuple
        return withUnsafePointer(to: &copy) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { cStr in
                String(cString: cStr)
            }
        }
    }

    private func fileSizeOnDisk(path: String) -> UInt64? {
        var st = stat()
        guard stat(path, &st) == 0, st.st_size > 0 else { return nil }
        return UInt64(st.st_size)
    }

    private func isLoopbackOrWildcard(family: Int32, inSock: in_sockinfo) -> Bool {
        if family == AF_INET {
            let addr = inSock.insi_laddr.ina_46.i46a_addr4.s_addr
            let hostAddr = UInt32(bigEndian: addr)
            // 0.0.0.0 or 127.0.0.0/8
            return hostAddr == 0 || (hostAddr >> 24) == 127
        }
        if family == AF_INET6 {
            var addr6 = inSock.insi_laddr.ina_6
            return withUnsafeBytes(of: &addr6) { bytes in
                guard bytes.count == 16 else { return false }
                let allZero = bytes.allSatisfy { $0 == 0 }
                let isLoopback = bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1
                // IPv4-mapped ::ffff:127.0.0.1
                let isMappedLoopback = bytes.prefix(10).allSatisfy { $0 == 0 }
                    && bytes[10] == 0xff && bytes[11] == 0xff
                    && bytes[12] == 127
                return allZero || isLoopback || isMappedLoopback
            }
        }
        return false
    }

    /// Produces a compact, privacy-safe summary of command line arguments (redacts secrets).
    public static func sanitizeCommandLineSummary(_ args: [String], maxLength: Int = 180) -> String? {
        guard !args.isEmpty else { return nil }
        let secretFlags: Set<String> = [
            "--api-key", "--apikey", "--token", "--hf-token", "--password",
            "--secret", "--auth", "--bearer", "-k"
        ]
        var sanitized: [String] = []
        var redactNext = false

        for (idx, arg) in args.enumerated() {
            if redactNext {
                sanitized.append("<redacted>")
                redactNext = false
                continue
            }
            let lower = arg.lowercased()
            if secretFlags.contains(lower) {
                sanitized.append(arg)
                redactNext = true
                continue
            }
            if let eqIdx = arg.firstIndex(of: "=") {
                let flag = String(arg[..<eqIdx]).lowercased()
                if secretFlags.contains(flag) || flag.contains("token") || flag.contains("key") || flag.contains("secret") {
                    sanitized.append("\(arg[..<eqIdx])=<redacted>")
                    continue
                }
            }
            if idx == 0 {
                sanitized.append(URL(fileURLWithPath: arg).lastPathComponent)
            } else {
                sanitized.append(arg)
            }
        }

        let joined = sanitized.joined(separator: " ")
        if joined.count <= maxLength {
            return joined
        }
        return String(joined.prefix(maxLength - 1)) + "…"
    }
}
