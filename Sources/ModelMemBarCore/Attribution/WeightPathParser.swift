import Foundation

public struct ParsedWeightInfo: Sendable, Equatable {
    public let displayName: String?
    public let quantization: String?
    public let parameterSize: String?
    public let ollamaBlobDigest: String?
    public let normalizedPath: String

    public init(
        displayName: String?,
        quantization: String? = nil,
        parameterSize: String? = nil,
        ollamaBlobDigest: String? = nil,
        normalizedPath: String
    ) {
        self.displayName = displayName
        self.quantization = quantization
        self.parameterSize = parameterSize
        self.ollamaBlobDigest = ollamaBlobDigest
        self.normalizedPath = normalizedPath
    }
}

public enum WeightPathParser {
    private static let unambiguousWeightExtensions: Set<String> = [
        "gguf", "safetensors", "mlmodelc", "mlpackage", "onnx", "mlx"
    ]

    private static let contextualWeightExtensions: Set<String> = [
        "bin", "pt", "pth", "ckpt", "weights"
    ]

    private static let modelPathHints: [String] = [
        "/.ollama/models/blobs/sha256-",
        "/.cache/huggingface/hub/models--",
        "/huggingface/hub/models--",
        "/.lmstudio/models/",
        "/.cache/lm-studio/models/",
        "/lmstudio/models/",
        "/mlx-community/",
        "/models/",
        "/checkpoints/",
        "/weights/",
        "/gguf/"
    ]

    private static let ignoredPathPrefixes: [String] = [
        "/System/", "/usr/lib/", "/usr/bin/", "/usr/sbin/", "/bin/", "/sbin/",
        "/Library/Apple/", "/private/var/db/"
    ]

    public static func isRelevantModelFilePath(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        for ignored in ignoredPathPrefixes where path.hasPrefix(ignored) {
            return false
        }

        let lower = path.lowercased()
        if lower.contains("/.ollama/models/blobs/sha256-") {
            return true
        }

        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        if unambiguousWeightExtensions.contains(ext) {
            return true
        }

        // Handle compiled CoreML bundle internal files: .../FooModel.mlmodelc/weights/weight.bin
        if lower.contains(".mlmodelc/") || lower.contains(".mlpackage/") {
            return true
        }

        if contextualWeightExtensions.contains(ext) {
            let filename = url.lastPathComponent.lowercased()
            if filename.contains("pytorch_model")
                || filename.contains("ggml-")
                || filename.contains("consolidated")
                || filename.contains("model.bin")
                || filename.contains("weights")
            {
                return true
            }
            if modelPathHints.contains(where: { lower.contains($0) }) {
                return true
            }
        }

        return false
    }

    public static func parse(path: String) -> ParsedWeightInfo? {
        guard !path.isEmpty else { return nil }

        // 1. Ollama blob: .../.ollama/models/blobs/sha256-<hex>
        if let digest = extractOllamaBlobDigest(from: path) {
            return ParsedWeightInfo(
                displayName: nil,
                ollamaBlobDigest: digest,
                normalizedPath: path
            )
        }

        // 2. Hugging Face Hub cache: .../models--<org>--<repo>/snapshots/<rev>/...
        if let hfName = extractHuggingFaceCacheRepo(from: path) {
            return ParsedWeightInfo(
                displayName: hfName,
                quantization: extractQuantization(from: path),
                parameterSize: extractParameterSize(from: hfName) ?? extractParameterSize(from: path),
                normalizedPath: path
            )
        }

        // 3. CoreML bundle: .../WhisperLargeV3.mlmodelc/...
        if let mlRange = path.range(of: ".mlmodelc", options: .caseInsensitive)
            ?? path.range(of: ".mlpackage", options: .caseInsensitive)
        {
            let bundlePath = String(path[..<mlRange.upperBound])
            let bundleName = URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
            if !bundleName.isEmpty {
                return ParsedWeightInfo(
                    displayName: bundleName,
                    quantization: extractQuantization(from: bundleName),
                    parameterSize: extractParameterSize(from: bundleName),
                    normalizedPath: bundlePath
                )
            }
        }

        // 4. LM Studio / generic GGUF / safetensors / weights file
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        let stem = url.deletingPathExtension().lastPathComponent

        if ext == "gguf" {
            let quant = extractQuantization(from: stem)
            let param = extractParameterSize(from: stem)
            let cleanName = cleanGGUFStem(stem, quantization: quant)
            return ParsedWeightInfo(
                displayName: cleanName.isEmpty ? stem : cleanName,
                quantization: quant,
                parameterSize: param,
                normalizedPath: path
            )
        }

        // Sharded weights like model-00001-of-00004.safetensors or weights.safetensors -> use parent folder name
        if unambiguousWeightExtensions.contains(ext) || contextualWeightExtensions.contains(ext) {
            let lowerStem = stem.lowercased()
            let isGenericShard = lowerStem == "model"
                || lowerStem == "weights"
                || lowerStem == "pytorch_model"
                || lowerStem.hasPrefix("model-0")
                || lowerStem.hasPrefix("pytorch_model-0")
                || lowerStem.hasPrefix("consolidated")
                || lowerStem.hasPrefix("diffusion_pytorch_model")

            let chosenName: String
            if isGenericShard {
                let parent = url.deletingLastPathComponent().lastPathComponent
                let grandParent = url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                if isSnapshotHash(parent), !grandParent.isEmpty {
                    chosenName = grandParent.replacingOccurrences(of: "models--", with: "").replacingOccurrences(of: "--", with: "/")
                } else if !parent.isEmpty, parent != "/" {
                    chosenName = parent
                } else {
                    chosenName = stem
                }
            } else {
                chosenName = stem
            }

            return ParsedWeightInfo(
                displayName: chosenName,
                quantization: extractQuantization(from: chosenName) ?? extractQuantization(from: path),
                parameterSize: extractParameterSize(from: chosenName),
                normalizedPath: path
            )
        }

        return nil
    }

    public static func extractOllamaBlobDigest(from text: String) -> String? {
        guard let range = text.range(of: #"sha256[-:]([0-9a-fA-F]{16,64})"#, options: .regularExpression) else {
            return nil
        }
        let matched = String(text[range]).lowercased()
        if matched.hasPrefix("sha256-") {
            return "sha256:" + matched.dropFirst("sha256-".count)
        }
        return matched
    }

    public static func extractHuggingFaceCacheRepo(from path: String) -> String? {
        guard let range = path.range(of: #"models--([^/]+)"#, options: .regularExpression) else {
            return nil
        }
        let segment = String(path[range]).dropFirst("models--".count)
        let parts = segment.components(separatedBy: "--")
        guard parts.count >= 2 else { return String(segment) }
        return "\(parts[0])/\(parts.dropFirst().joined(separator: "-"))"
    }

    public static func isHuggingFaceRepoID(_ token: String) -> Bool {
        guard !token.hasPrefix("/"),
              !token.hasPrefix("."),
              !token.hasPrefix("-"),
              !token.contains("://"),
              token.contains("/")
        else { return false }
        let parts = token.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let org = parts[0]
        let repo = parts[1]
        guard org.count >= 2, repo.count >= 2 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return org.unicodeScalars.allSatisfy { allowed.contains($0) }
            && repo.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    public static func extractQuantization(from text: String) -> String? {
        let patterns = [
            #"(?<![A-Za-z0-9])(IQ[1-4]_[A-Z0-9_]+|Q[2-8]_[A-Z0-9_]+)(?![A-Za-z0-9])"#,
            #"(?<![A-Za-z0-9])(FP16|BF16|FP32|FP8|F16|F32|INT8|INT4|MXFP4|NVFP4)(?![A-Za-z0-9])"#,
            #"(?<![A-Za-z0-9])([234568]-?bit)(?![A-Za-z0-9])"#
        ]
        for pattern in patterns {
            if let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                return String(text[range]).uppercased()
            }
        }
        return nil
    }

    public static func extractParameterSize(from text: String) -> String? {
        let pattern = #"(?<![A-Za-z0-9])(\d+(?:\.\d+)?[BM])(?![A-Za-z0-9])"#
        guard let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else {
            return nil
        }
        return String(text[range]).uppercased()
    }

    private static func cleanGGUFStem(_ stem: String, quantization: String?) -> String {
        var cleaned = stem
        if let quant = quantization {
            let escaped = NSRegularExpression.escapedPattern(for: quant)
            if let regex = try? NSRegularExpression(pattern: "[-_.]?\(escaped)$", options: .caseInsensitive) {
                let nsRange = NSRange(cleaned.startIndex..., in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: nsRange, withTemplate: "")
            }
        }
        return cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-_. "))
    }

    private static func isSnapshotHash(_ name: String) -> Bool {
        name.count >= 32 && name.allSatisfy { $0.isHexDigit }
    }
}

/// Resolves Ollama `sha256:<digest>` blobs to `model:tag` using local `~/.ollama/models/manifests`
/// as an offline fallback when Ollama HTTP API is unavailable or on a non-standard port.
public final class OllamaLocalManifestResolver: @unchecked Sendable {
    private let manifestsRoot: URL
    private let lock = NSLock()
    private var digestToModelName: [String: String] = [:]
    private var lastLoadedAt: Date = .distantPast
    private let reloadInterval: TimeInterval

    public init(
        manifestsRoot: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ollama/models/manifests", isDirectory: true),
        reloadInterval: TimeInterval = 60
    ) {
        self.manifestsRoot = manifestsRoot
        self.reloadInterval = reloadInterval
    }

    public func resolveModelName(forDigest digest: String) -> String? {
        let normalized = digest.lowercased().replacingOccurrences(of: "sha256-", with: "sha256:")
        lock.lock()
        let shouldReload = Date().timeIntervalSince(lastLoadedAt) > reloadInterval || digestToModelName.isEmpty
        lock.unlock()

        if shouldReload {
            reloadIndex()
        }

        lock.lock()
        defer { lock.unlock() }
        if let exact = digestToModelName[normalized] {
            return exact
        }
        // Prefix match if truncated hash
        for (key, value) in digestToModelName where key.hasPrefix(normalized) || normalized.hasPrefix(key) {
            return value
        }
        return nil
    }

    private func reloadIndex() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: manifestsRoot.path),
              let enumerator = fm.enumerator(
                  at: manifestsRoot,
                  includingPropertiesForKeys: [.isRegularFileKey],
                  options: [.skipsHiddenFiles]
              )
        else {
            lock.lock()
            lastLoadedAt = Date()
            lock.unlock()
            return
        }

        var map: [String: String] = [:]
        let rootComponents = manifestsRoot.standardizedFileURL.pathComponents

        for case let fileURL as URL in enumerator {
            guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: fileURL),
                  let manifest = try? JSONDecoder().decode(OllamaManifestFile.self, from: data)
            else {
                continue
            }

            let relComponents = Array(fileURL.standardizedFileURL.pathComponents.dropFirst(rootComponents.count))
            guard let modelTag = Self.formatModelTag(relativeComponents: relComponents) else { continue }

            for layer in manifest.layers {
                let isModelLayer = layer.mediaType.contains("ollama.image.model")
                    || layer.mediaType.contains("model")
                if isModelLayer {
                    map[layer.digest.lowercased()] = modelTag
                }
            }
        }

        lock.lock()
        digestToModelName = map
        lastLoadedAt = Date()
        lock.unlock()
    }

    public static func formatModelTag(relativeComponents: [String]) -> String? {
        // Typical layout: registry.ollama.ai / library / qwen3 / 32b
        // or registry.ollama.ai / hf.co / org / repo / Q4_K_M
        guard relativeComponents.count >= 2 else { return nil }
        let tag = relativeComponents.last!
        let rest = relativeComponents.dropLast()

        if rest.count >= 3, rest[0] == "registry.ollama.ai", rest[1] == "library" {
            let model = rest.dropFirst(2).joined(separator: "/")
            return "\(model):\(tag)"
        }
        if rest.count >= 2, rest[0] == "registry.ollama.ai" {
            let model = rest.dropFirst(1).joined(separator: "/")
            return "\(model):\(tag)"
        }
        let model = rest.joined(separator: "/")
        return "\(model):\(tag)"
    }

    private struct OllamaManifestFile: Decodable {
        struct Layer: Decodable {
            let mediaType: String
            let digest: String
        }
        let layers: [Layer]
    }
}
