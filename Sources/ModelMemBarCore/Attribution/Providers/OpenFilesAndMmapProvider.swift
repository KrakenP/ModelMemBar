import Foundation

public struct OpenFilesAndMmapProvider: ModelAttributionProvider {
    public let id = "files-and-mmap"
    private let manifestResolver: OllamaLocalManifestResolver

    public init(manifestResolver: OllamaLocalManifestResolver = OllamaLocalManifestResolver()) {
        self.manifestResolver = manifestResolver
    }

    public func evaluate(context: ProcessInspectionContext) async -> [AttributionCandidate] {
        let allFiles = context.openModelFiles + context.mappedModelFiles
        guard !allFiles.isEmpty else { return [] }

        // Group shards belonging to the same model display name and sum their weight sizes
        struct GroupedModel {
            var displayName: String
            var representativePath: String
            var quantization: String?
            var parameterSize: String?
            var totalBytes: UInt64
            var hasMapped: Bool
            var hasOpenFD: Bool
            var fileCount: Int
            var ollamaManifestResolved: Bool
        }

        var groups: [String: GroupedModel] = [:]

        for file in allFiles {
            guard let parsed = WeightPathParser.parse(path: file.path) else { continue }

            let resolvedName: String
            var manifestResolved = false
            if let name = parsed.displayName {
                resolvedName = name
            } else if let digest = parsed.ollamaBlobDigest,
                      let tag = manifestResolver.resolveModelName(forDigest: digest)
            {
                resolvedName = tag
                manifestResolved = true
            } else {
                continue
            }

            let fileSize = file.fileSizeBytes ?? 0
            if var existing = groups[resolvedName] {
                existing.totalBytes &+= fileSize
                existing.hasMapped = existing.hasMapped || file.isMemoryMapped
                existing.hasOpenFD = existing.hasOpenFD || !file.isMemoryMapped
                existing.fileCount += 1
                if existing.quantization == nil { existing.quantization = parsed.quantization }
                if existing.parameterSize == nil { existing.parameterSize = parsed.parameterSize }
                groups[resolvedName] = existing
            } else {
                groups[resolvedName] = GroupedModel(
                    displayName: resolvedName,
                    representativePath: parsed.normalizedPath,
                    quantization: parsed.quantization,
                    parameterSize: parsed.parameterSize,
                    totalBytes: fileSize,
                    hasMapped: file.isMemoryMapped,
                    hasOpenFD: !file.isMemoryMapped,
                    fileCount: 1,
                    ollamaManifestResolved: manifestResolved
                )
            }
        }

        let sorted = groups.values.sorted { lhs, rhs in
            if lhs.totalBytes != rhs.totalBytes {
                return lhs.totalBytes > rhs.totalBytes
            }
            return lhs.fileCount > rhs.fileCount
        }

        return sorted.prefix(2).map { group in
            let source: EvidenceSource = group.ollamaManifestResolved
                ? .ollamaManifest
                : (group.hasMapped ? .memoryMap : .openFile)

            let sizeNote = group.totalBytes > 0 ? " (\(ByteFormatter.formatAuto(group.totalBytes)))" : ""
            let shardNote = group.fileCount > 1 ? " · \(group.fileCount) 个分片" : ""
            let filename = URL(fileURLWithPath: group.representativePath).lastPathComponent
            let detail = "\(filename)\(sizeNote)\(shardNote)"

            // Weight files >= 100MB or mapped weights are strong high-confidence signals
            let confidence: AttributionConfidence = (group.totalBytes >= 100 * 1024 * 1024 || group.hasMapped)
                ? .high
                : .medium

            return AttributionCandidate(
                providerID: id,
                modelName: group.displayName,
                modelPath: group.representativePath,
                quantization: group.quantization,
                parameterSize: group.parameterSize,
                weightFileBytes: group.totalBytes > 0 ? group.totalBytes : nil,
                runtimeCategory: group.ollamaManifestResolved ? .ollama : context.effectiveRuntimeCategory,
                confidence: confidence,
                priority: group.hasMapped ? 76 : 72,
                evidence: [AttributionEvidence(source: source, detail: detail)],
                ollamaUnloadName: group.ollamaManifestResolved ? group.displayName : nil
            )
        }
    }
}
