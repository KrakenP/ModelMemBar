import Foundation

public struct MonitorConfiguration: Sendable {
    public let topProcessLimit: Int
    public let attributionThresholdBytes: UInt64

    public init(
        topProcessLimit: Int = 10,
        attributionThresholdBytes: UInt64 = 500 * 1024 * 1024
    ) {
        self.topProcessLimit = topProcessLimit
        self.attributionThresholdBytes = attributionThresholdBytes
    }
}

public final class MonitorCoordinator: @unchecked Sendable {
    private let memoryCollector: SystemMemoryCollecting
    private let gpuCollector: GPUCollecting
    private let processCollector: ProcessCollecting
    private let attributionEngine: ModelAttributionEngine
    public let configuration: MonitorConfiguration

    public init(
        memoryCollector: SystemMemoryCollecting = MachSystemMemoryCollector(),
        gpuCollector: GPUCollecting = IOKitGPUCollector(),
        processCollector: ProcessCollecting = DarwinProcessCollector(),
        attributionEngine: ModelAttributionEngine = ModelAttributionEngine(),
        configuration: MonitorConfiguration = MonitorConfiguration()
    ) {
        self.memoryCollector = memoryCollector
        self.gpuCollector = gpuCollector
        self.processCollector = processCollector
        self.attributionEngine = attributionEngine
        self.configuration = configuration
    }

    /// Ultra-lightweight menu bar refresh (only reads Mach VM stats + sysctl; < 0.2ms, zero process scans).
    public func collectMemoryOnly() -> SystemMemorySnapshot {
        memoryCollector.collect()
    }

    /// Full snapshot collection: system memory + GPU + Top N processes + modular model attribution.
    public func collectFullSnapshot(forceRefreshAttribution: Bool = false) async -> MonitorSnapshot {
        let startNs = DispatchTime.now().uptimeNanoseconds

        let memory = memoryCollector.collect()
        let gpu = gpuCollector.collect()
        let procResult = processCollector.collect(totalMemoryBytes: memory.totalBytes)

        let topSlice = Array(procResult.processes.prefix(configuration.topProcessLimit))

        // Collect all candidates to inspect: Top N + any AI runtime process outside Top N
        var candidateByPID: [Int32: ProcessRecord] = [:]
        for proc in topSlice {
            candidateByPID[proc.pid] = proc
        }
        for proc in procResult.processes where proc.isAIRuntime
            || AIRuntimeClassifier.isLikelyAICandidate(name: proc.name, executablePath: proc.executablePath)
        {
            candidateByPID[proc.pid] = proc
        }

        let attrResult = await attributionEngine.attribute(
            processes: Array(candidateByPID.values),
            forceRefresh: forceRefreshAttribution
        )

        let topWithAttribution = topSlice.map { proc in
            ProcessWithAttribution(process: proc, attribution: attrResult.attributions[proc.pid])
        }

        // Build deduplicated AI/Model list sorted by footprint descending
        let aiItems: [ProcessWithAttribution] = candidateByPID.values
            .map { ProcessWithAttribution(process: $0, attribution: attrResult.attributions[$0.pid]) }
            .filter { $0.isAIHighlighted }
            .sorted { $0.process.physFootprintBytes > $1.process.physFootprintBytes }

        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
        let diagnostics = MonitorDiagnostics(
            totalProcessesScanned: procResult.totalScanned,
            skippedPermissionDenied: procResult.skippedPermissionDenied,
            attributionCacheHits: attrResult.cacheHits,
            attributionInspections: attrResult.freshInspections,
            refreshDurationMs: elapsedMs
        )

        return MonitorSnapshot(
            timestamp: Date(),
            memory: memory,
            gpu: gpu,
            topProcesses: topWithAttribution,
            aiProcesses: aiItems,
            diagnostics: diagnostics
        )
    }

    public func invalidateAttributionCache() {
        attributionEngine.invalidateCache()
    }
}
