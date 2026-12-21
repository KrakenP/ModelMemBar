import Foundation

public enum AttributionConfidence: String, Sendable, Codable, Equatable, Comparable {
    case unknown
    case low
    case medium
    case high

    private var rank: Int {
        switch self {
        case .unknown: return 0
        case .low: return 1
        case .medium: return 2
        case .high: return 3
        }
    }

    public static func < (lhs: AttributionConfidence, rhs: AttributionConfidence) -> Bool {
        lhs.rank < rhs.rank
    }

    public var label: String {
        switch self {
        case .high: return "高置信度"
        case .medium: return "中置信度"
        case .low: return "低置信度"
        case .unknown: return "未识别"
        }
    }
}

public enum EvidenceSource: String, Sendable, Codable, Equatable {
    case ollamaAPI = "Ollama API"
    case ollamaManifest = "Ollama Manifest"
    case openAIAPI = "本地 API (/v1/models)"
    case llamaCppAPI = "llama.cpp API"
    case commandLine = "命令行参数"
    case openFile = "打开权重文件"
    case memoryMap = "内存映射 (mmap)"
    case processSummary = "进程摘要"
}

public struct AttributionEvidence: Sendable, Codable, Equatable {
    public let source: EvidenceSource
    public let detail: String

    public init(source: EvidenceSource, detail: String) {
        self.source = source
        self.detail = detail
    }
}

public enum InferenceActivityState: String, Sendable, Codable, Equatable {
    case generating
    case active
    case idle
    case unknown

    public var label: String {
        switch self {
        case .generating: return "推理中"
        case .active: return "活跃"
        case .idle: return "空闲"
        case .unknown: return "未知"
        }
    }
}

public struct InferenceMetrics: Sendable, Codable, Equatable {
    public let activityState: InferenceActivityState
    public let tokensPerSecond: Double?
    public let promptTokensPerSecond: Double?
    public let activeRequests: Int?
    public let metricsSource: String?

    public init(
        activityState: InferenceActivityState,
        tokensPerSecond: Double? = nil,
        promptTokensPerSecond: Double? = nil,
        activeRequests: Int? = nil,
        metricsSource: String? = nil
    ) {
        self.activityState = activityState
        self.tokensPerSecond = tokensPerSecond
        self.promptTokensPerSecond = promptTokensPerSecond
        self.activeRequests = activeRequests
        self.metricsSource = metricsSource
    }
}

public struct ModelAttribution: Sendable, Codable, Equatable {
    /// Human-readable model name (nil when unknown — never fabricate!)
    public let modelName: String?
    /// Full path or identifier useful for copying
    public let modelPath: String?
    /// Quantization tag if known (e.g. Q4_K_M, 4bit, FP16)
    public let quantization: String?
    /// Parameter size if known (e.g. 32B, 8B)
    public let parameterSize: String?
    /// Context window length if exposed by API/args
    public let contextLength: Int?
    /// Reported VRAM / unified memory size for the model (e.g. Ollama size_vram)
    public let modelMemoryBytes: UInt64?
    /// Weight file size on disk if resolved
    public let weightFileBytes: UInt64?
    /// Which runtime/framework was detected
    public let runtimeCategory: AIRuntimeCategory?
    public let confidence: AttributionConfidence
    public let evidence: [AttributionEvidence]
    /// Sanitized command line summary (never contains full env vars)
    public let commandLineSummary: String?
    /// Listening loopback ports owned by this process
    public let listeningPorts: [UInt16]
    /// Ollama model identifier (enables quick unload via keep_alive: 0)
    public let ollamaUnloadName: String?
    public let ollamaBaseURL: String?
    /// Optional real-time performance metrics (gracefully nil/degraded when unavailable)
    public let metrics: InferenceMetrics?

    public init(
        modelName: String?,
        modelPath: String? = nil,
        quantization: String? = nil,
        parameterSize: String? = nil,
        contextLength: Int? = nil,
        modelMemoryBytes: UInt64? = nil,
        weightFileBytes: UInt64? = nil,
        runtimeCategory: AIRuntimeCategory? = nil,
        confidence: AttributionConfidence,
        evidence: [AttributionEvidence] = [],
        commandLineSummary: String? = nil,
        listeningPorts: [UInt16] = [],
        ollamaUnloadName: String? = nil,
        ollamaBaseURL: String? = nil,
        metrics: InferenceMetrics? = nil
    ) {
        self.modelName = modelName
        self.modelPath = modelPath
        self.quantization = quantization
        self.parameterSize = parameterSize
        self.contextLength = contextLength
        self.modelMemoryBytes = modelMemoryBytes
        self.weightFileBytes = weightFileBytes
        self.runtimeCategory = runtimeCategory
        self.confidence = confidence
        self.evidence = evidence
        self.commandLineSummary = commandLineSummary
        self.listeningPorts = listeningPorts
        self.ollamaUnloadName = ollamaUnloadName
        self.ollamaBaseURL = ollamaBaseURL
        self.metrics = metrics
    }

    public var isIdentified: Bool {
        modelName != nil && confidence != .unknown
    }

    public var displayTitle: String {
        modelName ?? "未识别具体模型"
    }

    public var primaryEvidenceLabel: String {
        evidence.first?.source.rawValue ?? "未知来源"
    }
}
