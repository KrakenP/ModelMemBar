import Foundation

public struct OllamaRunningModel: Sendable, Codable, Equatable {
    public struct Details: Sendable, Codable, Equatable {
        public let format: String?
        public let family: String?
        public let parameterSize: String?
        public let quantizationLevel: String?

        enum CodingKeys: String, CodingKey {
            case format
            case family
            case parameterSize = "parameter_size"
            case quantizationLevel = "quantization_level"
        }
    }

    public let name: String
    public let model: String?
    public let size: UInt64?
    public let sizeVRAM: UInt64?
    public let digest: String?
    public let contextLength: Int?
    public let expiresAt: String?
    public let details: Details?

    enum CodingKeys: String, CodingKey {
        case name
        case model
        case size
        case sizeVRAM = "size_vram"
        case digest
        case contextLength = "context_length"
        case expiresAt = "expires_at"
        case details
    }

    public var effectiveName: String {
        !name.isEmpty ? name : (model ?? "unknown")
    }
}

public struct OllamaPSResponse: Sendable, Codable, Equatable {
    public let models: [OllamaRunningModel]
}

public final class OllamaAPIProvider: ModelAttributionProvider, @unchecked Sendable {
    public let id = "ollama-api"
    private let httpClient: LoopbackHTTPClient
    private let defaultPorts: [UInt16]

    private struct CachedPS {
        let models: [OllamaRunningModel]
        let fetchedAt: Date
    }

    private let lock = NSLock()
    private var cache: [String: CachedPS] = [:]

    public init(
        httpClient: LoopbackHTTPClient = URLSessionLoopbackHTTPClient(),
        defaultPorts: [UInt16] = [11434]
    ) {
        self.httpClient = httpClient
        self.defaultPorts = defaultPorts
    }

    public func evaluate(context: ProcessInspectionContext) async -> [AttributionCandidate] {
        let isOllamaProcess = context.effectiveRuntimeCategory == .ollama
            || !context.ollamaBlobDigests.isEmpty
            || context.process.name.lowercased().contains("ollama")
        guard isOllamaProcess else { return [] }

        // Prefer ports owned by this process, then default Ollama loopback port (11434)
        var portsToTry: [UInt16] = []
        for p in context.listeningPorts where !portsToTry.contains(p) {
            portsToTry.append(p)
        }
        for p in defaultPorts where !portsToTry.contains(p) {
            portsToTry.append(p)
        }

        for port in portsToTry {
            let baseURL = "http://127.0.0.1:\(port)"
            guard let models = await fetchRunningModels(baseURL: baseURL), !models.isEmpty else {
                continue
            }

            // 1. Exact digest match (deterministic 100% match for ollama runner / ollama_llama_server)
            if !context.ollamaBlobDigests.isEmpty {
                for digest in context.ollamaBlobDigests {
                    let normDigest = normalizeDigest(digest)
                    if let matched = models.first(where: { model in
                        guard let md = model.digest else { return false }
                        let normMD = normalizeDigest(md)
                        return normMD == normDigest || normMD.hasPrefix(normDigest) || normDigest.hasPrefix(normMD)
                    }) {
                        return [
                            makeCandidate(
                                model: matched,
                                baseURL: baseURL,
                                confidence: .high,
                                priority: 100,
                                evidenceDetail: "127.0.0.1:\(port)/api/ps 精确匹配 digest (\(normDigest.prefix(19))…)",
                                process: context.process
                            )
                        ]
                    }
                }
            }

            // Skip matching the tiny main `ollama serve` daemon if it only uses < 150 MB
            // and separate runner child processes hold the actual model weights.
            let isRunner = context.arguments.contains("runner")
                || context.process.name.lowercased().contains("llama")
                || context.process.physFootprintBytes >= 256 * 1024 * 1024
            guard isRunner else { continue }

            // 2. Single loaded model in Ollama -> direct match
            if models.count == 1, let only = models.first {
                return [
                    makeCandidate(
                        model: only,
                        baseURL: baseURL,
                        confidence: .high,
                        priority: 92,
                        evidenceDetail: "127.0.0.1:\(port)/api/ps 当前唯一活跃模型",
                        process: context.process
                    )
                ]
            }

            // 3. Multiple loaded models -> match by closest size_vram / size within 40% tolerance
            let footprint = Double(context.process.physFootprintBytes)
            let ranked = models.compactMap { model -> (OllamaRunningModel, Double)? in
                let reported = Double(model.sizeVRAM ?? model.size ?? 0)
                guard reported > 0 else { return nil }
                let relDiff = abs(reported - footprint) / max(reported, footprint)
                return (model, relDiff)
            }.sorted { $0.1 < $1.1 }

            if let best = ranked.first, best.1 <= 0.40 {
                return [
                    makeCandidate(
                        model: best.0,
                        baseURL: baseURL,
                        confidence: .medium,
                        priority: 74,
                        evidenceDetail: "127.0.0.1:\(port)/api/ps 按显存占用匹配 (偏差 \(Int(best.1 * 100))%)",
                        process: context.process
                    )
                ]
            }
        }

        return []
    }

    public static func unloadModel(
        name: String,
        baseURL: String = "http://127.0.0.1:11434",
        httpClient: LoopbackHTTPClient = URLSessionLoopbackHTTPClient()
    ) async throws {
        guard let url = URL(string: "\(baseURL)/api/generate") else {
            throw LoopbackClientError.invalidResponse
        }
        struct UnloadPayload: Encodable {
            let model: String
            let keep_alive: Int
        }
        let body = try JSONEncoder().encode(UnloadPayload(model: name, keep_alive: 0))
        _ = try await httpClient.postJSON(url: url, body: body, timeout: 4.0)
    }

    private func fetchRunningModels(baseURL: String) async -> [OllamaRunningModel]? {
        let now = Date()
        let cachedModels: [OllamaRunningModel]? = lock.withLock {
            if let cached = cache[baseURL], now.timeIntervalSince(cached.fetchedAt) < 1.5 {
                return cached.models
            }
            return nil
        }
        if let cachedModels {
            return cachedModels
        }

        guard let url = URL(string: "\(baseURL)/api/ps"),
              let response = await httpClient.get(url: url, timeout: 0.35),
              response.statusCode == 200,
              let decoded = try? JSONDecoder().decode(OllamaPSResponse.self, from: response.body)
        else {
            return nil
        }

        lock.withLock {
            cache[baseURL] = CachedPS(models: decoded.models, fetchedAt: now)
        }
        return decoded.models
    }

    private func makeCandidate(
        model: OllamaRunningModel,
        baseURL: String,
        confidence: AttributionConfidence,
        priority: Int,
        evidenceDetail: String,
        process: ProcessRecord
    ) -> AttributionCandidate {
        let isActive = (process.cpuPercent ?? 0) >= 15.0
        let metrics = InferenceMetrics(
            activityState: isActive ? .active : .idle,
            metricsSource: "Ollama /api/ps + CPU"
        )

        return AttributionCandidate(
            providerID: id,
            modelName: model.effectiveName,
            modelPath: model.digest,
            quantization: model.details?.quantizationLevel ?? WeightPathParser.extractQuantization(from: model.effectiveName),
            parameterSize: model.details?.parameterSize ?? WeightPathParser.extractParameterSize(from: model.effectiveName),
            contextLength: model.contextLength,
            modelMemoryBytes: model.sizeVRAM ?? model.size,
            weightFileBytes: model.size,
            runtimeCategory: .ollama,
            confidence: confidence,
            priority: priority,
            evidence: [AttributionEvidence(source: .ollamaAPI, detail: evidenceDetail)],
            ollamaUnloadName: model.effectiveName,
            ollamaBaseURL: baseURL,
            metrics: metrics
        )
    }

    private func normalizeDigest(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.hasPrefix("sha256:") { return lower }
        if lower.hasPrefix("sha256-") { return "sha256:" + lower.dropFirst("sha256-".count) }
        return "sha256:\(lower)"
    }
}
