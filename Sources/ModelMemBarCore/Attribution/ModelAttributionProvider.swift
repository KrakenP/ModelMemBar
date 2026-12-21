import Foundation

public struct AttributionCandidate: Sendable, Equatable {
    public let providerID: String
    public let modelName: String?
    public let modelPath: String?
    public let quantization: String?
    public let parameterSize: String?
    public let contextLength: Int?
    public let modelMemoryBytes: UInt64?
    public let weightFileBytes: UInt64?
    public let runtimeCategory: AIRuntimeCategory?
    public let confidence: AttributionConfidence
    /// Tie-breaker priority when confidence is equal (higher wins)
    public let priority: Int
    public let evidence: [AttributionEvidence]
    public let ollamaUnloadName: String?
    public let ollamaBaseURL: String?
    public let metrics: InferenceMetrics?

    public init(
        providerID: String,
        modelName: String?,
        modelPath: String? = nil,
        quantization: String? = nil,
        parameterSize: String? = nil,
        contextLength: Int? = nil,
        modelMemoryBytes: UInt64? = nil,
        weightFileBytes: UInt64? = nil,
        runtimeCategory: AIRuntimeCategory? = nil,
        confidence: AttributionConfidence,
        priority: Int = 0,
        evidence: [AttributionEvidence] = [],
        ollamaUnloadName: String? = nil,
        ollamaBaseURL: String? = nil,
        metrics: InferenceMetrics? = nil
    ) {
        self.providerID = providerID
        self.modelName = modelName
        self.modelPath = modelPath
        self.quantization = quantization
        self.parameterSize = parameterSize
        self.contextLength = contextLength
        self.modelMemoryBytes = modelMemoryBytes
        self.weightFileBytes = weightFileBytes
        self.runtimeCategory = runtimeCategory
        self.confidence = confidence
        self.priority = priority
        self.evidence = evidence
        self.ollamaUnloadName = ollamaUnloadName
        self.ollamaBaseURL = ollamaBaseURL
        self.metrics = metrics
    }
}

public struct ProcessInspectionContext: Sendable {
    public let process: ProcessRecord
    public let arguments: [String]
    public let commandLineSummary: String?
    public let openModelFiles: [ProcessFileEvidence]
    public let mappedModelFiles: [ProcessFileEvidence]
    public let listeningPorts: [UInt16]
    public let ollamaBlobDigests: [String]
    public let effectiveRuntimeCategory: AIRuntimeCategory?

    public init(
        process: ProcessRecord,
        arguments: [String],
        commandLineSummary: String?,
        openModelFiles: [ProcessFileEvidence],
        mappedModelFiles: [ProcessFileEvidence],
        listeningPorts: [UInt16],
        ollamaBlobDigests: [String],
        effectiveRuntimeCategory: AIRuntimeCategory?
    ) {
        self.process = process
        self.arguments = arguments
        self.commandLineSummary = commandLineSummary
        self.openModelFiles = openModelFiles
        self.mappedModelFiles = mappedModelFiles
        self.listeningPorts = listeningPorts
        self.ollamaBlobDigests = ollamaBlobDigests
        self.effectiveRuntimeCategory = effectiveRuntimeCategory
    }
}

/// Modular provider contract: implement this protocol to add attribution support
/// for a new local inference engine or model format.
public protocol ModelAttributionProvider: Sendable {
    var id: String { get }
    func evaluate(context: ProcessInspectionContext) async -> [AttributionCandidate]
}
