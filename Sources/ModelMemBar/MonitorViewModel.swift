import AppKit
import Foundation
import ModelMemBarCore
import Observation

public enum RefreshIntervalOption: Double, CaseIterable, Identifiable {
    case fast = 2.0
    case balanced = 5.0
    case powerSave = 10.0
    case paused = 0.0

    public var id: Double { rawValue }

    public var label: String {
        switch self {
        case .fast: return "2 秒"
        case .balanced: return "5 秒"
        case .powerSave: return "10 秒"
        case .paused: return "暂停"
        }
    }
}

public struct ActionBanner: Equatable {
    public let message: String
    public let isError: Bool
}

@MainActor
@Observable
public final class MonitorViewModel {
    public private(set) var memorySummary: SystemMemorySnapshot
    public private(set) var snapshot: MonitorSnapshot?
    public private(set) var isRefreshing = false
    public private(set) var actionBanner: ActionBanner?
    public var refreshOption: RefreshIntervalOption = .balanced {
        didSet { restartPollingLoop() }
    }
    public var isPopoverOpen: Bool = false {
        didSet {
            if isPopoverOpen {
                Task { await refreshFull(forceAttribution: false) }
            }
            restartPollingLoop()
        }
    }

    private let coordinator: MonitorCoordinator
    private let actionService: ProcessActionService
    @ObservationIgnored private nonisolated(unsafe) var pollingTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var bannerClearTask: Task<Void, Never>?

    public init(
        coordinator: MonitorCoordinator = MonitorCoordinator(),
        actionService: ProcessActionService = ProcessActionService()
    ) {
        self.coordinator = coordinator
        self.actionService = actionService
        self.memorySummary = coordinator.collectMemoryOnly()
        startPollingLoop()
    }

    deinit {
        pollingTask?.cancel()
        bannerClearTask?.cancel()
    }

    public var menuBarText: String {
        let used = ByteFormatter.formatCompactGB(memorySummary.usedBytes)
        let total = ByteFormatter.formatCompactGB(memorySummary.totalBytes)
        return "\(used)/\(total)G"
    }

    public var pressureLevel: MemoryPressureLevel {
        memorySummary.pressureLevel
    }

    public func refreshFull(forceAttribution: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let coord = coordinator
        let fresh = await Task.detached(priority: .utility) {
            await coord.collectFullSnapshot(forceRefreshAttribution: forceAttribution)
        }.value

        self.snapshot = fresh
        self.memorySummary = fresh.memory
    }

    public func refreshMemoryOnly() {
        let coord = coordinator
        Task.detached(priority: .utility) {
            let mem = coord.collectMemoryOnly()
            await MainActor.run { [weak self] in
                self?.memorySummary = mem
            }
        }
    }

    public func copyToPasteboard(_ text: String, label: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        showBanner("已复制\(label)", isError: false)
    }

    public func unloadOllamaModel(name: String, baseURL: String) async {
        do {
            try await actionService.unloadOllamaModel(name: name, baseURL: baseURL)
            showBanner("已请求卸载 Ollama 模型：\(name)", isError: false)
            coordinator.invalidateAttributionCache()
            // Brief settle delay for Ollama runner to release unified memory
            try? await Task.sleep(for: .milliseconds(600))
            await refreshFull(forceAttribution: true)
        } catch {
            showBanner("卸载失败：\(error.localizedDescription)", isError: true)
        }
    }

    public func confirmAndTerminate(item: ProcessWithAttribution) {
        let proc = item.process
        let modelNote = item.attribution?.isIdentified == true
            ? "\n关联模型：\(item.attribution!.displayTitle)"
            : ""

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "确认结束进程「\(proc.name)」？"
        alert.informativeText = """
        PID：\(proc.pid)
        物理内存占用：\(ByteFormatter.formatAuto(proc.physFootprintBytes))\(modelNote)

        将先发送温和终止信号（SIGTERM），未保存的数据可能会丢失。
        """
        alert.addButton(withTitle: "结束进程 (SIGTERM)")
        alert.addButton(withTitle: "强制结束 (SIGKILL)")
        alert.addButton(withTitle: "取消")

        let response = alert.runModal()
        guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn else {
            return
        }

        let forceKill = (response == .alertSecondButtonReturn)
        do {
            try actionService.terminateProcess(
                pid: proc.pid,
                expectedStartTimeEpoch: proc.startTimeEpoch,
                forceKill: forceKill
            )
            let sigName = forceKill ? "SIGKILL" : "SIGTERM"
            showBanner("已向 \(proc.name) (PID \(proc.pid)) 发送 \(sigName)", isError: false)
            coordinator.invalidateAttributionCache()
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                await refreshFull(forceAttribution: true)
            }
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
    }

    private func showBanner(_ message: String, isError: Bool) {
        actionBanner = ActionBanner(message: message, isError: isError)
        bannerClearTask?.cancel()
        bannerClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            self?.actionBanner = nil
        }
    }

    private func startPollingLoop() {
        pollingTask?.cancel()
        guard refreshOption != .paused else { return }

        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let interval = self.effectiveIntervalSeconds()
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }

                if self.isPopoverOpen {
                    await self.refreshFull(forceAttribution: false)
                } else {
                    // Low-power background mode: only sample Mach VM stats (< 0.2ms, zero process scans)
                    self.refreshMemoryOnly()
                }
            }
        }
    }

    private func restartPollingLoop() {
        startPollingLoop()
    }

    private func effectiveIntervalSeconds() -> Double {
        let base = refreshOption.rawValue
        guard base > 0 else { return 5.0 }
        // When popover is closed, relax polling slightly to preserve battery
        return isPopoverOpen ? base : max(base, 5.0)
    }
}
