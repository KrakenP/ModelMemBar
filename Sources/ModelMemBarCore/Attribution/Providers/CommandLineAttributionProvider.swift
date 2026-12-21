import Foundation

public struct CommandLineAttributionProvider: ModelAttributionProvider {
    public let id = "command-line"
    private let manifestResolver: OllamaLocalManifestResolver

    private static let modelFlags: Set<String> = [
        "-m", "--model", "--model-path", "--model_path", "--model-id",
        "--model-name", "-hf", "--hf-repo", "--checkpoint", "--weights"
    ]

    private static let contextFlags: Set<String> = [
        "-c", "--ctx-size", "--context-length", "--max-model-len", "--n-ctx"
    ]

    public init(manifestResolver: OllamaLocalManifestResolver = OllamaLocalManifestResolver()) {
        self.manifestResolver = manifestResolver
    }

    public func evaluate(context: ProcessInspectionContext) async -> [AttributionCandidate] {
        let args = context.arguments
        guard args.count >= 2 else { return [] }

        let contextLength = extractContextLength(from: args)
        let runtime = context.effectiveRuntimeCategory
        var candidates: [AttributionCandidate] = []

        // 1. Flag-based model arguments: -m <val>, --model=<val>, etc.
        var idx = 1
        while idx < args.count {
            let arg = args[idx]
            let lower = arg.lowercased()

            var value: String?
            var matchedFlag: String?

            if Self.modelFlags.contains(lower), idx + 1 < args.count {
                matchedFlag = arg
                value = args[idx + 1]
                idx += 2
            } else if let eqIdx = arg.firstIndex(of: "=") {
                let flag = String(arg[..<eqIdx]).lowercased()
                if Self.modelFlags.contains(flag) {
                    matchedFlag = String(arg[..<eqIdx])
                    value = String(arg[arg.index(after: eqIdx)...])
                }
                idx += 1
            } else {
                idx += 1
            }

            if let value, !value.isEmpty, let matchedFlag {
                if let candidate = buildCandidate(
                    fromToken: value,
                    evidenceDetail: "\(matchedFlag) \(shortenToken(value))",
                    contextLength: contextLength,
                    runtime: runtime,
                    confidence: .high,
                    priority: 80
                ) {
                    candidates.append(candidate)
                }
            }
        }

        // 2. Subcommand positional models: `vllm serve <model>` or `ollama run <model>`
        if candidates.isEmpty {
            for i in 1..<(args.count - 1) {
                let token = args[i].lowercased()
                let next = args[i + 1]
                guard !next.hasPrefix("-") else { continue }
                if token == "serve" && (runtime == .vllm || args.joined(separator: " ").lowercased().contains("vllm")) {
                    if let candidate = buildCandidate(
                        fromToken: next,
                        evidenceDetail: "vllm serve \(shortenToken(next))",
                        contextLength: contextLength,
                        runtime: .vllm,
                        confidence: .high,
                        priority: 80
                    ) {
                        candidates.append(candidate)
                    }
                } else if token == "run" && runtime == .ollama {
                    candidates.append(
                        AttributionCandidate(
                            providerID: id,
                            modelName: next,
                            quantization: WeightPathParser.extractQuantization(from: next),
                            parameterSize: WeightPathParser.extractParameterSize(from: next),
                            contextLength: contextLength,
                            runtimeCategory: .ollama,
                            confidence: .high,
                            priority: 75,
                            evidence: [AttributionEvidence(source: .commandLine, detail: "ollama run \(next)")],
                            ollamaUnloadName: next
                        )
                    )
                }
            }
        }

        // 3. Direct weight path tokens anywhere in argv
        if candidates.isEmpty {
            for arg in args.dropFirst() where !arg.hasPrefix("-") {
                guard WeightPathParser.isRelevantModelFilePath(arg) else { continue }
                if let candidate = buildCandidate(
                    fromToken: arg,
                    evidenceDetail: shortenToken(arg),
                    contextLength: contextLength,
                    runtime: runtime,
                    confidence: .medium,
                    priority: 65
                ) {
                    candidates.append(candidate)
                    break
                }
            }
        }

        return candidates
    }

    private func buildCandidate(
        fromToken token: String,
        evidenceDetail: String,
        contextLength: Int?,
        runtime: AIRuntimeCategory?,
        confidence: AttributionConfidence,
        priority: Int
    ) -> AttributionCandidate? {
        // Case A: Ollama blob hash in cmdline (e.g. ollama runner --model .../.ollama/models/blobs/sha256-...)
        if let digest = WeightPathParser.extractOllamaBlobDigest(from: token) {
            if let resolved = manifestResolver.resolveModelName(forDigest: digest) {
                return AttributionCandidate(
                    providerID: id,
                    modelName: resolved,
                    modelPath: token,
                    quantization: WeightPathParser.extractQuantization(from: resolved),
                    parameterSize: WeightPathParser.extractParameterSize(from: resolved),
                    contextLength: contextLength,
                    weightFileBytes: fileSizeIfExists(token),
                    runtimeCategory: runtime ?? .ollama,
                    confidence: .high,
                    priority: 78,
                    evidence: [
                        AttributionEvidence(source: .ollamaManifest, detail: "Blob \(digest.prefix(19))… → \(resolved)"),
                        AttributionEvidence(source: .commandLine, detail: evidenceDetail)
                    ],
                    ollamaUnloadName: resolved
                )
            }
            // Don't fabricate a model name from raw sha256; let OllamaAPIProvider resolve it
            return nil
        }

        // Case B: File path to weight or cache directory
        if token.hasPrefix("/") || token.hasPrefix("~") || WeightPathParser.isRelevantModelFilePath(token) {
            let expanded = (token as NSString).expandingTildeInPath
            if let parsed = WeightPathParser.parse(path: expanded), let name = parsed.displayName {
                return AttributionCandidate(
                    providerID: id,
                    modelName: name,
                    modelPath: expanded,
                    quantization: parsed.quantization,
                    parameterSize: parsed.parameterSize,
                    contextLength: contextLength,
                    weightFileBytes: fileSizeIfExists(expanded),
                    runtimeCategory: runtime,
                    confidence: confidence,
                    priority: priority,
                    evidence: [AttributionEvidence(source: .commandLine, detail: evidenceDetail)]
                )
            }
            // Directory path passed to --model (e.g. /Users/.../models/Qwen3-32B-4bit)
            let last = URL(fileURLWithPath: expanded).lastPathComponent
            if !last.isEmpty && last != "/" && last != "." {
                return AttributionCandidate(
                    providerID: id,
                    modelName: last,
                    modelPath: expanded,
                    quantization: WeightPathParser.extractQuantization(from: last),
                    parameterSize: WeightPathParser.extractParameterSize(from: last),
                    contextLength: contextLength,
                    weightFileBytes: fileSizeIfExists(expanded),
                    runtimeCategory: runtime,
                    confidence: confidence,
                    priority: priority - 5,
                    evidence: [AttributionEvidence(source: .commandLine, detail: evidenceDetail)]
                )
            }
        }

        // Case C: Hugging Face org/model ID
        if WeightPathParser.isHuggingFaceRepoID(token) {
            return AttributionCandidate(
                providerID: id,
                modelName: token,
                modelPath: token,
                quantization: WeightPathParser.extractQuantization(from: token),
                parameterSize: WeightPathParser.extractParameterSize(from: token),
                contextLength: contextLength,
                runtimeCategory: runtime,
                confidence: confidence,
                priority: priority,
                evidence: [AttributionEvidence(source: .commandLine, detail: evidenceDetail)]
            )
        }

        // Case D: Bare model identifier (e.g. qwen3:32b or llama3)
        if token.count >= 2 && token.count <= 128 && !token.contains(" ") {
            return AttributionCandidate(
                providerID: id,
                modelName: token,
                modelPath: token,
                quantization: WeightPathParser.extractQuantization(from: token),
                parameterSize: WeightPathParser.extractParameterSize(from: token),
                contextLength: contextLength,
                runtimeCategory: runtime,
                confidence: .medium,
                priority: priority - 10,
                evidence: [AttributionEvidence(source: .commandLine, detail: evidenceDetail)]
            )
        }

        return nil
    }

    private func extractContextLength(from args: [String]) -> Int? {
        for i in 1..<args.count {
            let arg = args[i]
            let lower = arg.lowercased()
            if Self.contextFlags.contains(lower), i + 1 < args.count, let val = Int(args[i + 1]), val > 0 {
                return val
            }
            if let eqIdx = arg.firstIndex(of: "=") {
                let flag = String(arg[..<eqIdx]).lowercased()
                if Self.contextFlags.contains(flag), let val = Int(arg[arg.index(after: eqIdx)...]), val > 0 {
                    return val
                }
            }
        }
        return nil
    }

    private func fileSizeIfExists(_ path: String) -> UInt64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? UInt64,
              size > 0
        else {
            return nil
        }
        return size
    }

    private func shortenToken(_ token: String) -> String {
        if token.count <= 72 { return token }
        let url = URL(fileURLWithPath: token)
        if token.hasPrefix("/") {
            return "…/" + url.lastPathComponent
        }
        return String(token.prefix(69)) + "…"
    }
}
