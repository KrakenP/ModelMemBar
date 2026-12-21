import Foundation

public struct ProcessWithAttribution: Sendable, Codable, Equatable, Identifiable {
    public var id: Int32 { process.pid }
    public let process: ProcessRecord
    public let attribution: ModelAttribution?

    public init(process: ProcessRecord, attribution: ModelAttribution?) {
        self.process = process
        self.attribution = attribution
    }

    public var effectiveAICategory: AIRuntimeCategory? {
        attribution?.runtimeCategory ?? process.aiCategory
    }

    public var isAIHighlighted: Bool {
        effectiveAICategory != nil || (attribution?.isIdentified == true)
    }
}

public struct MonitorDiagnostics: Sendable, Codable, Equatable {
    public let totalProcessesScanned: Int
    public let skippedPermissionDenied: Int
    public let attributionCacheHits: Int
    public let attributionInspections: Int
    public let refreshDurationMs: Double

    public init(
        totalProcessesScanned: Int = 0,
        skippedPermissionDenied: Int = 0,
        attributionCacheHits: Int = 0,
        attributionInspections: Int = 0,
        refreshDurationMs: Double = 0
    ) {
        self.totalProcessesScanned = totalProcessesScanned
        self.skippedPermissionDenied = skippedPermissionDenied
        self.attributionCacheHits = attributionCacheHits
        self.attributionInspections = attributionInspections
        self.refreshDurationMs = refreshDurationMs
    }
}

public struct MonitorSnapshot: Sendable, Codable, Equatable {
    public let timestamp: Date
    public let memory: SystemMemorySnapshot
    public let gpu: GPUSnapshot?
    public let topProcesses: [ProcessWithAttribution]
    /// Processes that have an identified local model or belong to an AI inference runtime
    public let aiProcesses: [ProcessWithAttribution]
    public let diagnostics: MonitorDiagnostics

    public init(
        timestamp: Date,
        memory: SystemMemorySnapshot,
        gpu: GPUSnapshot?,
        topProcesses: [ProcessWithAttribution],
        aiProcesses: [ProcessWithAttribution],
        diagnostics: MonitorDiagnostics
    ) {
        self.timestamp = timestamp
        self.memory = memory
        self.gpu = gpu
        self.topProcesses = topProcesses
        self.aiProcesses = aiProcesses
        self.diagnostics = diagnostics
    }
}
