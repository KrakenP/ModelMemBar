import Foundation

public struct AttributionRunResult: Sendable {
    public let attributions: [Int32: ModelAttribution]
    public let cacheHits: Int
    public let freshInspections: Int

    public init(attributions: [Int32: ModelAttribution], cacheHits: Int, freshInspections: Int) {
        self.attributions = attributions
        self.cacheHits = cacheHits
        self.freshInspections = freshInspections
    }
}

public final class ModelAttributionEngine: @unchecked Sendable {
    private let inspector: ProcessInspecting
    private let providers: [ModelAttributionProvider]
    private let cache: AttributionCache
    private let aiLiveCache: AttributionCache
    public let memoryThresholdBytes: UInt64

    public init(
        inspector: ProcessInspecting = DarwinProcessInspector(),
        providers: [ModelAttributionProvider]? = nil,
        cache: AttributionCache = AttributionCache(ttlSeconds: 30, footprintDeltaToleranceBytes: 64 * 1024 * 1024),
        aiLiveCache: AttributionCache = AttributionCache(ttlSeconds: 4, footprintDeltaToleranceBytes: 64 * 1024 * 1024),
        memoryThresholdBytes: UInt64 = 500 * 1024 * 1024
    ) {
        self.inspector = inspector
        self.providers = providers ?? Self.defaultProviders()
        self.cache = cache
        self.aiLiveCache = aiLiveCache
        self.memoryThresholdBytes = memoryThresholdBytes
    }

    public static func defaultProviders(
        httpClient: LoopbackHTTPClient = URLSessionLoopbackHTTPClient(),
        manifestResolver: OllamaLocalManifestResolver = OllamaLocalManifestResolver()
    ) -> [ModelAttributionProvider] {
        [
            CommandLineAttributionProvider(manifestResolver: manifestResolver),
            OpenFilesAndMmapProvider(manifestResolver: manifestResolver),
            OllamaAPIProvider(httpClient: httpClient),
            OpenAICompatibleAPIProvider(httpClient: httpClient)
        ]
    }

    public func shouldInspect(process: ProcessRecord) -> Bool {
        process.physFootprintBytes >= memoryThresholdBytes
            || process.isAIRuntime
            || AIRuntimeClassifier.isLikelyAICandidate(name: process.name, executablePath: process.executablePath)
    }

    public func attribute(
        processes: [ProcessRecord],
        forceRefresh: Bool = false
    ) async -> AttributionRunResult {
        let activeKeys = Set(processes.map(\.cacheKey))
        cache.prune(activeKeys: activeKeys)
        aiLiveCache.prune(activeKeys: activeKeys)

        let candidates = processes.filter { shouldInspect(process: $0) }
        var attributions: [Int32: ModelAttribution] = [:]
        var cacheHits = 0
        var freshInspections = 0

        for process in candidates {
            if !forceRefresh {
                if let cached = lookupCache(for: process) {
                    attributions[process.pid] = cached
                    cacheHits += 1
                    continue
                }
            }

            let attribution = await inspectSingleProcess(process)
            attributions[process.pid] = attribution
            storeCache(for: process, attribution: attribution)
            freshInspections += 1
        }

        return AttributionRunResult(
            attributions: attributions,
            cacheHits: cacheHits,
            freshInspections: freshInspections
        )
    }

    public func invalidateCache() {
        cache.invalidateAll()
        aiLiveCache.invalidateAll()
    }

    private func lookupCache(for process: ProcessRecord) -> ModelAttribution? {
        if let aiCached = aiLiveCache.lookup(
            key: process.cacheKey,
            currentFootprintBytes: process.physFootprintBytes
        ) {
            return aiCached
        }
        return cache.lookup(
            key: process.cacheKey,
            currentFootprintBytes: process.physFootprintBytes
        )
    }

    private func storeCache(for process: ProcessRecord, attribution: ModelAttribution) {
        // Active AI processes with listening APIs use shorter TTL so live tokens/s updates smoothly;
        // general high-memory apps (Chrome, Xcode, etc.) reuse the 30s cache to stay ultra low-overhead.
        let hasLiveAPI = !attribution.listeningPorts.isEmpty || attribution.ollamaBaseURL != nil
        if attribution.isIdentified && hasLiveAPI {
            aiLiveCache.store(
                key: process.cacheKey,
                attribution: attribution,
                footprintBytes: process.physFootprintBytes
            )
        } else {
            cache.store(
                key: process.cacheKey,
                attribution: attribution,
                footprintBytes: process.physFootprintBytes
            )
        }
    }

    private func inspectSingleProcess(_ process: ProcessRecord) async -> ModelAttribution {
        let arguments = inspector.readCommandLine(pid: process.pid)
        let summary = DarwinProcessInspector.sanitizeCommandLineSummary(arguments)
        let effectiveRuntime = AIRuntimeClassifier.classify(
            name: process.name,
            executablePath: process.executablePath,
            arguments: arguments
        ) ?? process.aiCategory

        let openFiles = inspector.readOpenModelFiles(pid: process.pid)

        var digests = Set<String>()
        for arg in arguments {
            if let d = WeightPathParser.extractOllamaBlobDigest(from: arg) {
                digests.insert(d)
            }
        }
        for file in openFiles {
            if let d = WeightPathParser.extractOllamaBlobDigest(from: file.path) {
                digests.insert(d)
            }
        }

        // Only scan listening sockets for AI runtimes or processes >= threshold
        let listeningPorts: [UInt16] = (effectiveRuntime != nil || process.physFootprintBytes >= memoryThresholdBytes)
            ? inspector.readListeningLoopbackPorts(pid: process.pid)
            : []

        // Defer PROC_PIDREGIONPATHINFO (mmap scan) unless needed:
        // skip mmap scan if openFiles already found weight files or if it's a tiny non-AI process.
        let shouldScanMmap = openFiles.isEmpty
            && (effectiveRuntime != nil || process.physFootprintBytes >= memoryThresholdBytes)
            && !hasObviousNonBlobModelArg(arguments)

        let mappedFiles: [ProcessFileEvidence] = shouldScanMmap
            ? inspector.readMappedModelFiles(pid: process.pid)
            : []

        for file in mappedFiles {
            if let d = WeightPathParser.extractOllamaBlobDigest(from: file.path) {
                digests.insert(d)
            }
        }

        let context = ProcessInspectionContext(
            process: process,
            arguments: arguments,
            commandLineSummary: summary,
            openModelFiles: openFiles,
            mappedModelFiles: mappedFiles,
            listeningPorts: listeningPorts,
            ollamaBlobDigests: Array(digests).sorted(),
            effectiveRuntimeCategory: effectiveRuntime
        )

        var allCandidates: [AttributionCandidate] = []
        for provider in providers {
            let found = await provider.evaluate(context: context)
            allCandidates.append(contentsOf: found)
        }

        return mergeCandidates(allCandidates, context: context)
    }

    private func mergeCandidates(
        _ candidates: [AttributionCandidate],
        context: ProcessInspectionContext
    ) -> ModelAttribution {
        let namedCandidates = candidates
            .filter { $0.modelName != nil && $0.confidence != .unknown }
            .sorted { lhs, rhs in
                if lhs.confidence != rhs.confidence {
                    return lhs.confidence > rhs.confidence
                }
                return lhs.priority > rhs.priority
            }

        let mergedMetrics = candidates.compactMap(\.metrics).first { $0.tokensPerSecond != nil }
            ?? candidates.compactMap(\.metrics).first { $0.activityState == .generating }
            ?? candidates.compactMap(\.metrics).first

        guard let best = namedCandidates.first else {
            // Honest boundary handling: never guess or fabricate a model name
            let fallbackDetail = context.commandLineSummary ?? context.process.name
            let fallbackMetrics: InferenceMetrics? = context.effectiveRuntimeCategory != nil
                ? synthesizeDegradedMetrics(for: context.process)
                : mergedMetrics

            return ModelAttribution(
                modelName: nil,
                modelPath: nil,
                runtimeCategory: context.effectiveRuntimeCategory,
                confidence: .unknown,
                evidence: [
                    AttributionEvidence(source: .processSummary, detail: fallbackDetail)
                ],
                commandLineSummary: context.commandLineSummary,
                listeningPorts: context.listeningPorts,
                metrics: fallbackMetrics
            )
        }

        // Enrich the winning candidate with complementary metadata from lower-priority providers
        var modelPath = best.modelPath
        var quantization = best.quantization
        var parameterSize = best.parameterSize
        var contextLength = best.contextLength
        var modelMemoryBytes = best.modelMemoryBytes
        var weightFileBytes = best.weightFileBytes
        var runtimeCategory = best.runtimeCategory ?? context.effectiveRuntimeCategory
        var ollamaUnloadName = best.ollamaUnloadName
        var ollamaBaseURL = best.ollamaBaseURL

        var evidence: [AttributionEvidence] = []
        var seenEvidence = Set<String>()
        for candidate in namedCandidates {
            if modelPath == nil || (modelPath?.hasPrefix("sha256:") == true && candidate.modelPath?.hasPrefix("/") == true) {
                modelPath = candidate.modelPath ?? modelPath
            }
            if quantization == nil { quantization = candidate.quantization }
            if parameterSize == nil { parameterSize = candidate.parameterSize }
            if contextLength == nil { contextLength = candidate.contextLength }
            if modelMemoryBytes == nil { modelMemoryBytes = candidate.modelMemoryBytes }
            if weightFileBytes == nil { weightFileBytes = candidate.weightFileBytes }
            if runtimeCategory == nil { runtimeCategory = candidate.runtimeCategory }
            if ollamaUnloadName == nil { ollamaUnloadName = candidate.ollamaUnloadName }
            if ollamaBaseURL == nil { ollamaBaseURL = candidate.ollamaBaseURL }

            for item in candidate.evidence {
                let key = "\(item.source.rawValue)|\(item.detail)"
                if seenEvidence.insert(key).inserted {
                    evidence.append(item)
                }
            }
        }

        let finalMetrics = mergedMetrics ?? synthesizeDegradedMetrics(for: context.process)

        return ModelAttribution(
            modelName: best.modelName,
            modelPath: modelPath,
            quantization: quantization,
            parameterSize: parameterSize,
            contextLength: contextLength,
            modelMemoryBytes: modelMemoryBytes,
            weightFileBytes: weightFileBytes,
            runtimeCategory: runtimeCategory,
            confidence: best.confidence,
            evidence: evidence,
            commandLineSummary: context.commandLineSummary,
            listeningPorts: context.listeningPorts,
            ollamaUnloadName: ollamaUnloadName,
            ollamaBaseURL: ollamaBaseURL ?? (ollamaUnloadName != nil ? "http://127.0.0.1:11434" : nil),
            metrics: finalMetrics
        )
    }

    private func synthesizeDegradedMetrics(for process: ProcessRecord) -> InferenceMetrics {
        let isActive = (process.cpuPercent ?? 0) >= 15.0
        return InferenceMetrics(
            activityState: isActive ? .active : .idle,
            metricsSource: "状态参考（未暴露吞吐指标）"
        )
    }

    private func hasObviousNonBlobModelArg(_ args: [String]) -> Bool {
        for arg in args.dropFirst() {
            let lower = arg.lowercased()
            if (lower.hasSuffix(".gguf") || lower.hasSuffix(".safetensors"))
                && !lower.contains("sha256-")
            {
                return true
            }
        }
        return false
    }
}
