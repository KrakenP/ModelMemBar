import Foundation
import Testing
@testable import ModelMemBarCore

// MARK: - Test Doubles

private final class FakeInspector: ProcessInspecting, @unchecked Sendable {
    var argsByPID: [Int32: [String]] = [:]
    var openFilesByPID: [Int32: [ProcessFileEvidence]] = [:]
    var mappedFilesByPID: [Int32: [ProcessFileEvidence]] = [:]
    var portsByPID: [Int32: [UInt16]] = [:]
    var inspectCallCount = 0

    func readCommandLine(pid: Int32) -> [String] {
        inspectCallCount += 1
        return argsByPID[pid] ?? []
    }

    func readOpenModelFiles(pid: Int32) -> [ProcessFileEvidence] {
        openFilesByPID[pid] ?? []
    }

    func readMappedModelFiles(pid: Int32) -> [ProcessFileEvidence] {
        mappedFilesByPID[pid] ?? []
    }

    func readListeningLoopbackPorts(pid: Int32) -> [UInt16] {
        portsByPID[pid] ?? []
    }
}

private final class FakeLoopbackHTTPClient: LoopbackHTTPClient, @unchecked Sendable {
    var getResponses: [String: HTTPResponseData] = [:]
    var lastPostedURL: URL?
    var lastPostedBody: Data?

    func get(url: URL, timeout: TimeInterval) async -> HTTPResponseData? {
        guard URLSessionLoopbackHTTPClient.isLoopbackURL(url) else { return nil }
        return getResponses[url.absoluteString]
    }

    func postJSON(url: URL, body: Data, timeout: TimeInterval) async throws -> HTTPResponseData {
        guard URLSessionLoopbackHTTPClient.isLoopbackURL(url) else {
            throw LoopbackClientError.nonLoopbackHostRejected(url.host ?? "")
        }
        lastPostedURL = url
        lastPostedBody = body
        return HTTPResponseData(statusCode: 200, body: Data("{\"done\":true}".utf8))
    }
}

// MARK: - Parser & Guardrail Tests

@Suite("WeightPathParser & Low-Level Parsers")
struct ParserTests {
    @Test("Parses GGUF filename with quantization and parameter size")
    func parseGGUF() {
        let path = "/Users/demo/.lmstudio/models/lmstudio-community/Qwen2.5-14B-Instruct-GGUF/Qwen2.5-14B-Instruct-Q4_K_M.gguf"
        let parsed = WeightPathParser.parse(path: path)
        #expect(parsed?.displayName == "Qwen2.5-14B-Instruct")
        #expect(parsed?.quantization == "Q4_K_M")
        #expect(parsed?.parameterSize == "14B")
    }

    @Test("Parses HuggingFace hub cache path to org/repo")
    func parseHuggingFaceCache() {
        let path = "/Users/demo/.cache/huggingface/hub/models--mlx-community--Qwen3-32B-4bit/snapshots/8f4e2a1b/model-00001-of-00004.safetensors"
        let parsed = WeightPathParser.parse(path: path)
        #expect(parsed?.displayName == "mlx-community/Qwen3-32B-4bit")
        #expect(parsed?.quantization == "4BIT")
        #expect(parsed?.parameterSize == "32B")
    }

    @Test("Extracts Ollama blob sha256 digest without fabricating model name")
    func parseOllamaBlob() {
        let path = "/Users/demo/.ollama/models/blobs/sha256-abcdef0123456789abcdef0123456789"
        let parsed = WeightPathParser.parse(path: path)
        #expect(parsed?.displayName == nil)
        #expect(parsed?.ollamaBlobDigest == "sha256:abcdef0123456789abcdef0123456789")
    }

    @Test("Parses CoreML compiled bundle path")
    func parseCoreMLBundle() {
        let path = "/Users/demo/Models/WhisperLargeV3.mlmodelc/weights/weight.bin"
        #expect(WeightPathParser.isRelevantModelFilePath(path))
        let parsed = WeightPathParser.parse(path: path)
        #expect(parsed?.displayName == "WhisperLargeV3")
    }

    @Test("Rejects system binaries as model files")
    func ignoresSystemBinaries() {
        #expect(!WeightPathParser.isRelevantModelFilePath("/usr/bin/python3"))
        #expect(!WeightPathParser.isRelevantModelFilePath("/System/Library/Frameworks/CoreML.framework/model.bin"))
    }

    @Test("Parses KERN_PROCARGS2 binary layout without reading env vars")
    func parseProcArgs2() {
        var bytes: [UInt8] = []
        var argc: Int32 = 3
        withUnsafeBytes(of: &argc) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: "/usr/local/bin/llama-server\0\0\0".utf8)
        bytes.append(contentsOf: "llama-server\0".utf8)
        bytes.append(contentsOf: "-m\0".utf8)
        bytes.append(contentsOf: "/models/qwen3-8b-Q8_0.gguf\0".utf8)
        bytes.append(contentsOf: "SECRET_ENV=should_never_be_read\0".utf8)

        let parsed = DarwinProcessInspector.parseProcArgs2(buffer: bytes)
        #expect(parsed == ["llama-server", "-m", "/models/qwen3-8b-Q8_0.gguf"])
    }

    @Test("Redacts secret flags in command line summary")
    func sanitizeCommandLineSummary() {
        let args = ["/opt/bin/vllm", "serve", "Qwen/Qwen3-8B", "--api-key", "sk-secret-123", "--hf-token=hf_abc"]
        let summary = DarwinProcessInspector.sanitizeCommandLineSummary(args)
        #expect(summary?.contains("sk-secret-123") == false)
        #expect(summary?.contains("hf_abc") == false)
        #expect(summary?.contains("<redacted>") == true)
    }

    @Test("Enforces loopback-only HTTP policy")
    func loopbackOnlyPolicy() {
        #expect(URLSessionLoopbackHTTPClient.isLoopbackURL(URL(string: "http://127.0.0.1:11434/api/ps")!))
        #expect(URLSessionLoopbackHTTPClient.isLoopbackURL(URL(string: "http://localhost:8080/v1/models")!))
        #expect(!URLSessionLoopbackHTTPClient.isLoopbackURL(URL(string: "https://api.openai.com/v1/models")!))
        #expect(!URLSessionLoopbackHTTPClient.isLoopbackURL(URL(string: "http://192.168.1.50:11434/api/ps")!))
    }

    @Test("Parses llama.cpp and vLLM Prometheus metrics")
    func parsePrometheusMetrics() {
        let llamaMetrics = """
        # HELP llamacpp:predicted_tokens_seconds Average generation throughput
        llamacpp:predicted_tokens_seconds 42.65
        llamacpp:prompt_tokens_seconds 310.2
        llamacpp:requests_processing 1
        """
        let parsedLlama = OpenAICompatibleAPIProvider.parsePrometheusMetrics(llamaMetrics)
        #expect(parsedLlama?.activityState == .generating)
        #expect(parsedLlama?.tokensPerSecond == 42.65)
        #expect(parsedLlama?.activeRequests == 1)

        let vllmMetrics = """
        vllm:avg_generation_throughput_toks_per_s{model_name="Qwen3"} 58.4
        vllm:num_requests_running{model_name="Qwen3"} 2
        """
        let parsedVLLM = OpenAICompatibleAPIProvider.parsePrometheusMetrics(vllmMetrics)
        #expect(parsedVLLM?.activityState == .generating)
        #expect(parsedVLLM?.tokensPerSecond == 58.4)
        #expect(parsedVLLM?.activeRequests == 2)
    }
}

// MARK: - Attribution Engine Tests

@Suite("ModelAttributionEngine")
struct AttributionEngineTests {
    @Test("Resolves Ollama sha256 runner blob via /api/ps with high confidence")
    func ollamaDigestAttribution() async throws {
        let inspector = FakeInspector()
        inspector.argsByPID[4201] = [
            "/usr/local/bin/ollama", "runner",
            "--model", "/Users/demo/.ollama/models/blobs/sha256-99887766554433221100aabbccddeeff",
            "--port", "51234"
        ]

        let http = FakeLoopbackHTTPClient()
        let psJSON = """
        {
          "models": [
            {
              "name": "qwen3:32b",
              "model": "qwen3:32b",
              "size": 19800000000,
              "size_vram": 19800000000,
              "digest": "sha256:99887766554433221100aabbccddeeff",
              "context_length": 32768,
              "details": {
                "parameter_size": "32.8B",
                "quantization_level": "Q4_K_M"
              }
            }
          ]
        }
        """
        http.getResponses["http://127.0.0.1:11434/api/ps"] = HTTPResponseData(statusCode: 200, body: Data(psJSON.utf8))

        let engine = ModelAttributionEngine(
            inspector: inspector,
            providers: ModelAttributionEngine.defaultProviders(httpClient: http)
        )
        let proc = ProcessRecord(
            pid: 4201, ppid: 100, uid: 501,
            name: "ollama", executablePath: "/usr/local/bin/ollama",
            startTimeEpoch: 1_700_000_000,
            physFootprintBytes: 20 * 1024 * 1024 * 1024,
            residentBytes: 20 * 1024 * 1024 * 1024,
            memoryRatio: 0.31,
            aiCategory: .ollama
        )

        let result = await engine.attribute(processes: [proc])
        let attr = try #require(result.attributions[4201])
        #expect(attr.modelName == "qwen3:32b")
        #expect(attr.confidence == .high)
        #expect(attr.quantization == "Q4_K_M")
        #expect(attr.contextLength == 32768)
        #expect(attr.ollamaUnloadName == "qwen3:32b")

        // Verify unload sends keep_alive: 0 to loopback /api/generate
        try await OllamaAPIProvider.unloadModel(name: "qwen3:32b", baseURL: "http://127.0.0.1:11434", httpClient: http)
        #expect(http.lastPostedURL?.absoluteString == "http://127.0.0.1:11434/api/generate")
        let postedStr = String(data: http.lastPostedBody ?? Data(), encoding: .utf8) ?? ""
        #expect(postedStr.contains("\"keep_alive\":0"))
        #expect(postedStr.contains("\"model\":\"qwen3:32b\""))
    }

    @Test("Combines llama-server command line, /props, and live /metrics tokens/s")
    func llamaServerCombinedAttributionAndMetrics() async throws {
        let inspector = FakeInspector()
        inspector.argsByPID[5100] = [
            "/opt/homebrew/bin/llama-server",
            "-m", "/Users/demo/Models/DeepSeek-R1-Distill-Qwen-14B-Q4_K_M.gguf",
            "-c", "16384",
            "--port", "8080"
        ]
        inspector.portsByPID[5100] = [8080]

        let http = FakeLoopbackHTTPClient()
        http.getResponses["http://127.0.0.1:8080/metrics"] = HTTPResponseData(
            statusCode: 200,
            body: Data("llamacpp:predicted_tokens_seconds 37.5\nllamacpp:requests_processing 1\n".utf8)
        )

        let engine = ModelAttributionEngine(
            inspector: inspector,
            providers: ModelAttributionEngine.defaultProviders(httpClient: http)
        )
        let proc = ProcessRecord(
            pid: 5100, ppid: 1, uid: 501,
            name: "llama-server", executablePath: "/opt/homebrew/bin/llama-server",
            startTimeEpoch: 1_700_000_100,
            physFootprintBytes: 9 * 1024 * 1024 * 1024,
            residentBytes: 9 * 1024 * 1024 * 1024,
            memoryRatio: 0.14,
            aiCategory: .llamaCpp
        )

        let result = await engine.attribute(processes: [proc])
        let attr = try #require(result.attributions[5100])
        #expect(attr.modelName == "DeepSeek-R1-Distill-Qwen-14B")
        #expect(attr.quantization == "Q4_K_M")
        #expect(attr.contextLength == 16384)
        #expect(attr.confidence == .high)
        #expect(attr.metrics?.tokensPerSecond == 37.5)
        #expect(attr.metrics?.activityState == .generating)
    }

    @Test("Identifies mmap sharded safetensors weights when cmdline has no model arg")
    func mmapShardedSafetensorsAttribution() async throws {
        let inspector = FakeInspector()
        inspector.argsByPID[6200] = ["python3", "serve_local.py"]
        inspector.mappedFilesByPID[6200] = [
            ProcessFileEvidence(
                path: "/Users/demo/.cache/huggingface/hub/models--mlx-community--Qwen3-32B-4bit/snapshots/a1b2c3d4/model-00001-of-00004.safetensors",
                fileSizeBytes: 4_500_000_000,
                isMemoryMapped: true
            ),
            ProcessFileEvidence(
                path: "/Users/demo/.cache/huggingface/hub/models--mlx-community--Qwen3-32B-4bit/snapshots/a1b2c3d4/model-00002-of-00004.safetensors",
                fileSizeBytes: 4_500_000_000,
                isMemoryMapped: true
            )
        ]

        let http = FakeLoopbackHTTPClient()
        let engine = ModelAttributionEngine(
            inspector: inspector,
            providers: ModelAttributionEngine.defaultProviders(httpClient: http)
        )
        let proc = ProcessRecord(
            pid: 6200, ppid: 1, uid: 501,
            name: "python3", executablePath: "/usr/bin/python3",
            startTimeEpoch: 1_700_000_200,
            physFootprintBytes: 18 * 1024 * 1024 * 1024,
            residentBytes: 18 * 1024 * 1024 * 1024,
            memoryRatio: 0.28,
            cpuPercent: 45.0
        )

        let result = await engine.attribute(processes: [proc])
        let attr = try #require(result.attributions[6200])
        #expect(attr.modelName == "mlx-community/Qwen3-32B-4bit")
        #expect(attr.weightFileBytes == 9_000_000_000)
        #expect(attr.confidence == .high)
        #expect(attr.evidence.contains(where: { $0.source == .memoryMap }))
        // Graceful metrics degradation to active CPU reference
        #expect(attr.metrics?.tokensPerSecond == nil)
        #expect(attr.metrics?.activityState == .active)
    }

    @Test("Honest unknown boundary handling and cache reuse / invalidation")
    func unknownBoundaryAndCacheBehavior() async throws {
        let inspector = FakeInspector()
        inspector.argsByPID[7300] = ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "--type=renderer"]

        let http = FakeLoopbackHTTPClient()
        let engine = ModelAttributionEngine(
            inspector: inspector,
            providers: ModelAttributionEngine.defaultProviders(httpClient: http)
        )
        let proc1 = ProcessRecord(
            pid: 7300, ppid: 1, uid: 501,
            name: "Google Chrome", executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            startTimeEpoch: 1_700_000_300,
            physFootprintBytes: 800 * 1024 * 1024,
            residentBytes: 900 * 1024 * 1024,
            memoryRatio: 0.012
        )

        // First call inspects fresh
        let first = await engine.attribute(processes: [proc1])
        let attr = try #require(first.attributions[7300])
        #expect(attr.modelName == nil)
        #expect(attr.displayTitle == "未识别具体模型")
        #expect(attr.confidence == .unknown)
        #expect(first.freshInspections == 1)
        #expect(first.cacheHits == 0)

        // Second call with small footprint change (< 64MB) hits cache without calling inspector again
        let proc2 = ProcessRecord(
            pid: 7300, ppid: 1, uid: 501,
            name: "Google Chrome", executablePath: proc1.executablePath,
            startTimeEpoch: proc1.startTimeEpoch,
            physFootprintBytes: 820 * 1024 * 1024,
            residentBytes: 920 * 1024 * 1024,
            memoryRatio: 0.013
        )
        let second = await engine.attribute(processes: [proc2])
        #expect(second.cacheHits == 1)
        #expect(second.freshInspections == 0)
        #expect(inspector.inspectCallCount == 1)

        // Third call with large footprint jump (> 64MB) invalidates cache and re-inspects
        let proc3 = ProcessRecord(
            pid: 7300, ppid: 1, uid: 501,
            name: "Google Chrome", executablePath: proc1.executablePath,
            startTimeEpoch: proc1.startTimeEpoch,
            physFootprintBytes: 1_050 * 1024 * 1024,
            residentBytes: 1_100 * 1024 * 1024,
            memoryRatio: 0.016
        )
        let third = await engine.attribute(processes: [proc3])
        #expect(third.freshInspections == 1)
        #expect(inspector.inspectCallCount == 2)
    }
}
