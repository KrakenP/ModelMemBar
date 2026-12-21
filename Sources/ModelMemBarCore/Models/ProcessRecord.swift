import Foundation

public enum AIRuntimeCategory: String, Sendable, Codable, Equatable, CaseIterable {
    case ollama
    case llamaCpp
    case lmStudio
    case mlx
    case vllm
    case pythonAI
    case whisper
    case comfyUI
    case otherAI

    public var displayName: String {
        switch self {
        case .ollama: return "Ollama"
        case .llamaCpp: return "llama.cpp"
        case .lmStudio: return "LM Studio"
        case .mlx: return "MLX"
        case .vllm: return "vLLM"
        case .pythonAI: return "Python AI"
        case .whisper: return "Whisper"
        case .comfyUI: return "ComfyUI"
        case .otherAI: return "AI Runtime"
        }
    }
}

public struct ProcessCacheKey: Hashable, Sendable, Codable {
    public let pid: Int32
    public let startTimeEpoch: Int64

    public init(pid: Int32, startTimeEpoch: Int64) {
        self.pid = pid
        self.startTimeEpoch = startTimeEpoch
    }
}

public struct ProcessRecord: Sendable, Codable, Equatable, Identifiable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let ppid: Int32
    public let uid: UInt32
    public let name: String
    public let executablePath: String
    public let startTimeEpoch: Int64
    /// True physical footprint (ri_phys_footprint) matching macOS Activity Monitor
    public let physFootprintBytes: UInt64
    /// Resident Set Size (ri_resident_size) kept for reference comparison
    public let residentBytes: UInt64
    /// Share of total physical RAM (0.0 ... 1.0)
    public let memoryRatio: Double
    /// Approximate CPU utilization % across refresh window (0 ... N*100)
    public let cpuPercent: Double?
    public let aiCategory: AIRuntimeCategory?

    public init(
        pid: Int32,
        ppid: Int32,
        uid: UInt32,
        name: String,
        executablePath: String,
        startTimeEpoch: Int64,
        physFootprintBytes: UInt64,
        residentBytes: UInt64,
        memoryRatio: Double,
        cpuPercent: Double? = nil,
        aiCategory: AIRuntimeCategory? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.name = name
        self.executablePath = executablePath
        self.startTimeEpoch = startTimeEpoch
        self.physFootprintBytes = physFootprintBytes
        self.residentBytes = residentBytes
        self.memoryRatio = memoryRatio
        self.cpuPercent = cpuPercent
        self.aiCategory = aiCategory
    }

    public var isAIRuntime: Bool {
        aiCategory != nil
    }

    public var cacheKey: ProcessCacheKey {
        ProcessCacheKey(pid: pid, startTimeEpoch: startTimeEpoch)
    }
}

public enum AIRuntimeClassifier {
    public static func classify(name: String, executablePath: String, arguments: [String] = []) -> AIRuntimeCategory? {
        let lowerName = name.lowercased()
        let lowerPath = executablePath.lowercased()
        let lowerArgs = arguments.joined(separator: " ").lowercased()

        if lowerName.contains("ollama") || lowerPath.contains("/ollama") {
            return .ollama
        }
        if lowerName.contains("llama-server")
            || lowerName.contains("llama-cli")
            || lowerName.contains("llama_server")
            || lowerName == "llama"
            || lowerPath.contains("llama-server")
            || lowerPath.contains("llama.cpp")
        {
            return .llamaCpp
        }
        if lowerName.contains("lm studio")
            || lowerName == "lms"
            || lowerPath.contains("lm studio.app")
            || lowerPath.contains("/.lmstudio/")
        {
            return .lmStudio
        }
        if lowerName.contains("mlx")
            || lowerArgs.contains("mlx_lm")
            || lowerArgs.contains("mlx_vlm")
            || lowerArgs.contains("mlx-audio")
            || lowerArgs.contains("mlx.core")
        {
            return .mlx
        }
        if lowerName.contains("vllm") || lowerArgs.contains("vllm") || lowerArgs.contains("sglang") {
            return .vllm
        }
        if lowerName.contains("whisper") || lowerArgs.contains("whisper") {
            return .whisper
        }
        if lowerArgs.contains("comfyui") || lowerPath.contains("comfyui") {
            return .comfyUI
        }
        if lowerName.contains("koboldcpp") || lowerName.contains("tabbyapi") || lowerName.contains("exo") {
            return .otherAI
        }
        if lowerName.hasPrefix("python") || lowerPath.contains("/python") || lowerName == "uvicorn" {
            // Python processes are flagged as Python AI if args mention ML frameworks or if caller treats them as candidates
            let aiHints = [
                "transformers", "torch", "diffusers", "llama_cpp", "vllm",
                "mlx", "huggingface", "safetensors", ".gguf", "litellm",
                "fastapi", "uvicorn", "gradio", "ollama", "open-webui", "sonook"
            ]
            if aiHints.contains(where: { lowerArgs.contains($0) }) {
                return .pythonAI
            }
        }
        return nil
    }

    /// Quick pre-filter using only process name and executable path (no sysctl argv call).
    public static func isLikelyAICandidate(name: String, executablePath: String) -> Bool {
        let lowerName = name.lowercased()
        let lowerPath = executablePath.lowercased()
        if classify(name: name, executablePath: executablePath, arguments: []) != nil {
            return true
        }
        if lowerName.hasPrefix("python") || lowerPath.contains("/python") {
            return true
        }
        if lowerName.contains("bun") || lowerName.contains("node") {
            return lowerPath.contains("lm studio") || lowerPath.contains("ollama")
        }
        return false
    }
}
