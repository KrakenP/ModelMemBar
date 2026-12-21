import Darwin
import Foundation

public enum ProcessActionError: Error, LocalizedError, Sendable {
    case processNoLongerMatches(pid: Int32)
    case permissionDenied(pid: Int32)
    case signalFailed(pid: Int32, code: Int32)

    public var errorDescription: String? {
        switch self {
        case .processNoLongerMatches(let pid):
            return "进程 PID \(pid) 已退出或被复用，已取消操作以防误杀。"
        case .permissionDenied(let pid):
            return "没有权限结束进程 PID \(pid)（属于其他用户或受系统保护）。"
        case .signalFailed(let pid, let code):
            return "向 PID \(pid) 发送信号失败（errno=\(code)）。"
        }
    }
}

public struct ProcessActionService: Sendable {
    private let httpClient: LoopbackHTTPClient

    public init(httpClient: LoopbackHTTPClient = URLSessionLoopbackHTTPClient()) {
        self.httpClient = httpClient
    }

    /// Safely terminates a process after verifying `(pid, startTimeEpoch)` still matches,
    /// protecting against PID reuse races.
    public func terminateProcess(
        pid: Int32,
        expectedStartTimeEpoch: Int64,
        forceKill: Bool = false
    ) throws {
        // Verify PID identity before signaling
        if expectedStartTimeEpoch > 0 {
            var bsdInfo = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            let ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, size)
            guard ret == size, Int64(bsdInfo.pbi_start_tvsec) == expectedStartTimeEpoch else {
                throw ProcessActionError.processNoLongerMatches(pid: pid)
            }
        }

        let sig: Int32 = forceKill ? SIGKILL : SIGTERM
        if kill(pid, sig) != 0 {
            let err = errno
            if err == EPERM || err == EACCES {
                throw ProcessActionError.permissionDenied(pid: pid)
            }
            if err == ESRCH {
                throw ProcessActionError.processNoLongerMatches(pid: pid)
            }
            throw ProcessActionError.signalFailed(pid: pid, code: err)
        }
    }

    public func unloadOllamaModel(name: String, baseURL: String = "http://127.0.0.1:11434") async throws {
        try await OllamaAPIProvider.unloadModel(name: name, baseURL: baseURL, httpClient: httpClient)
    }
}
