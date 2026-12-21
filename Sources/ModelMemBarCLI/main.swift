import Foundation
import ModelMemBarCore

@main
struct ModelMemBarCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        let jsonMode = args.contains("--json")
        var topN = 10
        var thresholdMB: UInt64 = 500

        var idx = 0
        while idx < args.count {
            if args[idx] == "--top", idx + 1 < args.count, let v = Int(args[idx + 1]), v > 0 {
                topN = v
                idx += 2
            } else if args[idx] == "--threshold-mb", idx + 1 < args.count, let v = UInt64(args[idx + 1]) {
                thresholdMB = v
                idx += 2
            } else if args[idx] == "-h" || args[idx] == "--help" {
                print("""
                Usage: modelmem-cli [options]
                  --json              Output snapshot as JSON
                  --top <N>           Number of top memory processes (default: 10)
                  --threshold-mb <M>  Memory threshold in MB for attribution (default: 500)
                """)
                return
            } else {
                idx += 1
            }
        }

        let engine = ModelAttributionEngine(memoryThresholdBytes: thresholdMB * 1024 * 1024)
        let coordinator = MonitorCoordinator(
            attributionEngine: engine,
            configuration: MonitorConfiguration(
                topProcessLimit: topN,
                attributionThresholdBytes: thresholdMB * 1024 * 1024
            )
        )

        let snapshot = await coordinator.collectFullSnapshot(forceRefreshAttribution: true)

        if jsonMode {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(snapshot), let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            return
        }

        printPretty(snapshot)
    }

    private static func printPretty(_ s: MonitorSnapshot) {
        let m = s.memory
        print("=== 系统内存概览 (Activity Monitor 口径) ===")
        print("已用 / 总计 : \(ByteFormatter.formatGB(m.usedBytes)) / \(ByteFormatter.formatGB(m.totalBytes)) (\(ByteFormatter.formatPercent(m.usedRatio)))")
        let freePct = m.memoryFreePercent.map { " (剩余率 \($0)%)" } ?? ""
        print("内存压力    : \(m.pressureLevel.label)\(freePct)")
        print("拆分明细    : App \(ByteFormatter.formatGB(m.appBytes)) | Active \(ByteFormatter.formatGB(m.activeBytes)) | Wired \(ByteFormatter.formatGB(m.wiredBytes)) | Compressed \(ByteFormatter.formatGB(m.compressedBytes)) | Cached \(ByteFormatter.formatGB(m.cachedBytes))")
        print("可用余量    : \(ByteFormatter.formatGB(m.availableBytes)) | Swap: \(ByteFormatter.formatGB(m.swap.usedBytes)) / \(ByteFormatter.formatGB(m.swap.totalBytes))")
        if let gpu = s.gpu, let util = gpu.primaryUtilizationPercent {
            let gpuMem = gpu.inUseSystemMemoryBytes.map { " | GPU 内存 \(ByteFormatter.formatGB($0))" } ?? ""
            print("Apple GPU   : 利用率 \(util)%\(gpuMem)")
        } else {
            print("Apple GPU   : 暂不可用（已优雅降级）")
        }

        print("\n=== Top \(s.topProcesses.count) 高内存进程 (按 Footprint 排序) ===")
        for (i, item) in s.topProcesses.enumerated() {
            let p = item.process
            let aiTag = item.effectiveAICategory.map { " [\($0.displayName)]" } ?? ""
            let line = String(
                format: "%2d. %-24s PID %-6d %8s (%5s)%s",
                i + 1,
                (p.name as NSString).utf8String!,
                p.pid,
                (ByteFormatter.formatAuto(p.physFootprintBytes) as NSString).utf8String!,
                (ByteFormatter.formatPercent(p.memoryRatio) as NSString).utf8String!,
                (aiTag as NSString).utf8String!
            )
            print(line)
            if let attr = item.attribution {
                let modelText = attr.isIdentified
                    ? "模型: \(attr.displayTitle) [\(attr.confidence.label) · \(attr.primaryEvidenceLabel)]"
                    : "模型: 未识别具体模型"
                var extras: [String] = []
                if let q = attr.quantization { extras.append(q) }
                if let ctx = attr.contextLength { extras.append("ctx:\(ctx)") }
                if let tps = attr.metrics?.tokensPerSecond {
                    extras.append(String(format: "%.1f tok/s", tps))
                } else if let state = attr.metrics?.activityState {
                    extras.append(state.label)
                }
                let extraStr = extras.isEmpty ? "" : " (\(extras.joined(separator: ", ")))"
                print("    └─ \(modelText)\(extraStr)")
            }
        }

        let d = s.diagnostics
        print("\n[诊断] 扫描进程 \(d.totalProcessesScanned) 个 | 跳过无权限 \(d.skippedPermissionDenied) 个 | 本次归因检测 \(d.attributionInspections) 个 | 耗时 \(String(format: "%.1f", d.refreshDurationMs)) ms")
    }
}
