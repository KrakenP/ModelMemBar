import Foundation

public final class OpenAICompatibleAPIProvider: ModelAttributionProvider, @unchecked Sendable {
    public let id = "openai-compatible-api"
    private let httpClient: LoopbackHTTPClient

    private struct PortProbeCacheEntry {
        let candidate: AttributionCandidate?
        let metrics: InferenceMetrics?
        let fetchedAt: Date
    }

    private let lock = NSLock()
    private var portCache: [UInt16: PortProbeCacheEntry] = [:]

    public init(httpClient: LoopbackHTTPClient = URLSessionLoopbackHTTPClient()) {
        self.httpClient = httpClient
    }

    public func evaluate(context: ProcessInspectionContext) async -> [AttributionCandidate] {
        // Avoid probing Ollama's port here (handled with richer detail by OllamaAPIProvider)
        let ownedPorts = context.listeningPorts.filter { $0 != 11434 }

        var portsToProbe: [(port: UInt16, isOwned: Bool)] = ownedPorts.map { ($0, true) }

        // Fallback well-known local ports ONLY when process matches that runtime and owns no listening port
        if portsToProbe.isEmpty {
            switch context.effectiveRuntimeCategory {
            case .lmStudio:
                portsToProbe.append((1234, false))
            case .llamaCpp:
                portsToProbe.append((8080, false))
            case .mlx:
                portsToProbe.append((8080, false))
            case .vllm:
                portsToProbe.append((8000, false))
            default:
                break
            }
        }

        guard !portsToProbe.isEmpty else { return [] }

        var results: [AttributionCandidate] = []
        for (port, isOwned) in portsToProbe.prefix(3) {
            if let probed = await probePort(
                port: port,
                isOwnedByProcess: isOwned,
                runtime: context.effectiveRuntimeCategory
            ) {
                results.append(probed)
            }
        }
        return results
    }

    private func probePort(
        port: UInt16,
        isOwnedByProcess: Bool,
        runtime: AIRuntimeCategory?
    ) async -> AttributionCandidate? {
        let baseURL = "http://127.0.0.1:\(port)"

        // 1. Try /v1/models (OpenAI-compatible: LM Studio, llama-server, mlx_lm.server, vLLM)
        var modelName: String?
        var modelPath: String?
        var contextLength: Int?
        var evidence: [AttributionEvidence] = []
        var detectedRuntime = runtime

        if let modelsURL = URL(string: "\(baseURL)/v1/models"),
           let response = await httpClient.get(url: modelsURL, timeout: 0.30),
           response.statusCode == 200,
           let parsed = parseOpenAIModels(data: response.body)
        {
            if parsed.count == 1, let only = parsed.first {
                modelName = cleanModelIdentifier(only.id)
                modelPath = only.id
                evidence.append(
                    AttributionEvidence(
                        source: .openAIAPI,
                        detail: "127.0.0.1:\(port)/v1/models 返回活跃模型 \(only.id)"
                    )
                )
            } else if parsed.count > 1 {
                // Only pick a loaded model if status/state explicitly says loaded; otherwise note count without guessing
                if let loaded = parsed.first(where: { $0.state?.lowercased() == "loaded" }) {
                    modelName = cleanModelIdentifier(loaded.id)
                    modelPath = loaded.id
                    evidence.append(
                        AttributionEvidence(
                            source: .openAIAPI,
                            detail: "127.0.0.1:\(port)/v1/models 已加载模型 \(loaded.id)"
                        )
                    )
                }
            }
        }

        // 2. Try llama.cpp /props (gives exact model_path and n_ctx!)
        if let propsURL = URL(string: "\(baseURL)/props"),
           let response = await httpClient.get(url: propsURL, timeout: 0.25),
           response.statusCode == 200,
           let props = try? JSONDecoder().decode(LlamaCppPropsResponse.self, from: response.body)
        {
            detectedRuntime = detectedRuntime ?? .llamaCpp
            contextLength = props.defaultGenerationSettings?.nCtx ?? contextLength
            if let rawModelPath = props.modelPath ?? props.modelAlias, !rawModelPath.isEmpty {
                let parsed = WeightPathParser.parse(path: rawModelPath)
                modelName = parsed?.displayName ?? cleanModelIdentifier(rawModelPath)
                modelPath = rawModelPath
                evidence.insert(
                    AttributionEvidence(
                        source: .llamaCppAPI,
                        detail: "127.0.0.1:\(port)/props → \(URL(fileURLWithPath: rawModelPath).lastPathComponent)"
                    ),
                    at: 0
                )
            }
        }

        // 3. Try real-time performance metrics (/metrics for llama.cpp / vLLM, and /slots for llama.cpp)
        let metrics = await probeRealtimeMetrics(baseURL: baseURL, runtime: detectedRuntime)

        guard modelName != nil || metrics != nil else {
            return nil
        }

        let confidence: AttributionConfidence
        let priority: Int
        if modelName == nil {
            confidence = .unknown
            priority = 10
        } else if isOwnedByProcess {
            confidence = .high
            priority = 88
        } else {
            confidence = .medium
            priority = 66
        }

        return AttributionCandidate(
            providerID: id,
            modelName: modelName,
            modelPath: modelPath,
            quantization: modelPath.flatMap { WeightPathParser.extractQuantization(from: $0) }
                ?? modelName.flatMap { WeightPathParser.extractQuantization(from: $0) },
            parameterSize: modelName.flatMap { WeightPathParser.extractParameterSize(from: $0) },
            contextLength: contextLength,
            runtimeCategory: detectedRuntime,
            confidence: confidence,
            priority: priority,
            evidence: evidence,
            metrics: metrics
        )
    }

    private func probeRealtimeMetrics(baseURL: String, runtime: AIRuntimeCategory?) async -> InferenceMetrics? {
        // A. Prometheus /metrics (llama.cpp server --metrics or vLLM /metrics)
        if let metricsURL = URL(string: "\(baseURL)/metrics"),
           let response = await httpClient.get(url: metricsURL, timeout: 0.25),
           response.statusCode == 200,
           let text = String(data: response.body, encoding: .utf8),
           let parsed = Self.parsePrometheusMetrics(text)
        {
            return parsed
        }

        // B. llama.cpp /slots endpoint (detects active generation even when --metrics is off)
        if runtime == .llamaCpp || runtime == nil,
           let slotsURL = URL(string: "\(baseURL)/slots"),
           let response = await httpClient.get(url: slotsURL, timeout: 0.20),
           response.statusCode == 200,
           let slots = try? JSONDecoder().decode([LlamaCppSlot].self, from: response.body),
           !slots.isEmpty
        {
            let activeCount = slots.filter { $0.isProcessing == true }.count
            return InferenceMetrics(
                activityState: activeCount > 0 ? .generating : .idle,
                activeRequests: activeCount,
                metricsSource: "llama.cpp /slots"
            )
        }

        return nil
    }

    /// Pure parser for llama.cpp and vLLM Prometheus `/metrics` output (unit-testable).
    public static func parsePrometheusMetrics(_ text: String) -> InferenceMetrics? {
        var predictedTokPerSec: Double?
        var promptTokPerSec: Double?
        var requestsProcessing: Int?
        var sourceLabel: String?

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }

            // Match metric_name{labels} value  OR  metric_name value
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2, let value = Double(parts[parts.count - 1]) else { continue }
            let metricHeader = String(parts[0])
            let metricName = metricHeader.split(separator: "{").first.map(String.init) ?? metricHeader

            switch metricName {
            case "llamacpp:predicted_tokens_seconds":
                predictedTokPerSec = value
                sourceLabel = "llama.cpp /metrics"
            case "llamacpp:prompt_tokens_seconds":
                promptTokPerSec = value
                sourceLabel = "llama.cpp /metrics"
            case "llamacpp:requests_processing":
                requestsProcessing = Int(value)
                sourceLabel = "llama.cpp /metrics"
            case "vllm:avg_generation_throughput_toks_per_s":
                predictedTokPerSec = value
                sourceLabel = "vLLM /metrics"
            case "vllm:avg_prompt_throughput_toks_per_s":
                promptTokPerSec = value
                sourceLabel = "vLLM /metrics"
            case "vllm:num_requests_running":
                requestsProcessing = Int(value)
                sourceLabel = "vLLM /metrics"
            default:
                break
            }
        }

        guard sourceLabel != nil else { return nil }

        let state: InferenceActivityState
        if let active = requestsProcessing, active > 0 {
            state = .generating
        } else if let tps = predictedTokPerSec, tps > 0.1 {
            state = .active
        } else {
            state = .idle
        }

        return InferenceMetrics(
            activityState: state,
            tokensPerSecond: (predictedTokPerSec ?? 0) > 0 ? predictedTokPerSec : nil,
            promptTokensPerSecond: (promptTokPerSec ?? 0) > 0 ? promptTokPerSec : nil,
            activeRequests: requestsProcessing,
            metricsSource: sourceLabel
        )
    }

    private func parseOpenAIModels(data: Data) -> [OpenAIModelItem]? {
        guard let decoded = try? JSONDecoder().decode(OpenAIModelsResponse.self, from: data) else {
            return nil
        }
        return decoded.data
    }

    private func cleanModelIdentifier(_ raw: String) -> String {
        if raw.hasPrefix("/") || raw.lowercased().hasSuffix(".gguf") {
            return WeightPathParser.parse(path: raw)?.displayName ?? URL(fileURLWithPath: raw).lastPathComponent
        }
        return raw
    }

    private struct OpenAIModelsResponse: Decodable {
        let data: [OpenAIModelItem]
    }

    private struct OpenAIModelItem: Decodable {
        let id: String
        let state: String?
    }

    private struct LlamaCppPropsResponse: Decodable {
        struct GenSettings: Decodable {
            let nCtx: Int?
            enum CodingKeys: String, CodingKey {
                case nCtx = "n_ctx"
            }
        }
        let modelPath: String?
        let modelAlias: String?
        let defaultGenerationSettings: GenSettings?

        enum CodingKeys: String, CodingKey {
            case modelPath = "model_path"
            case modelAlias = "model_alias"
            case defaultGenerationSettings = "default_generation_settings"
        }
    }

    private struct LlamaCppSlot: Decodable {
        let isProcessing: Bool?
        enum CodingKeys: String, CodingKey {
            case isProcessing = "is_processing"
        }
    }
}
