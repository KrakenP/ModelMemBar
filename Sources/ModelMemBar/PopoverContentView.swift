import AppKit
import ModelMemBarCore
import SwiftUI

struct PopoverContentView: View {
    @Bindable var viewModel: MonitorViewModel
    @State private var expandedPID: Int32?

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()

            if let banner = viewModel.actionBanner {
                bannerView(banner)
                Divider()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    memoryCardSection

                    if let aiItems = viewModel.snapshot?.aiProcesses, !aiItems.isEmpty {
                        activeModelsSection(items: aiItems)
                    }

                    topProcessesSection
                }
                .padding(12)
            }
            .frame(maxHeight: 540)

            Divider()
            footerSection
        }
        .frame(width: 420)
        .background(.regularMaterial)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(pressureColor(viewModel.memorySummary.pressureLevel))
                    .frame(width: 8, height: 8)
                Text("统一内存")
                    .font(.system(size: 13, weight: .semibold))
                Text(viewModel.memorySummary.pressureLevel.label)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(pressureColor(viewModel.memorySummary.pressureLevel).opacity(0.15))
                    .foregroundStyle(pressureColor(viewModel.memorySummary.pressureLevel))
                    .clipShape(Capsule())
                if let freePct = viewModel.memorySummary.memoryFreePercent {
                    Text("余量 \(freePct)%")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            Spacer()

            if let gpu = viewModel.snapshot?.gpu, let util = gpu.primaryUtilizationPercent {
                HStack(spacing: 3) {
                    Image(systemName: "cpu")
                        .font(.system(size: 10))
                    Text("GPU \(util)%")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.accentColor.opacity(0.12))
                .foregroundStyle(Color.accentColor)
                .clipShape(Capsule())
            }

            Button {
                Task { await viewModel.refreshFull(forceAttribution: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .rotationEffect(.degrees(viewModel.isRefreshing ? 360 : 0))
                    .animation(
                        viewModel.isRefreshing
                            ? .linear(duration: 0.8).repeatForever(autoreverses: false)
                            : .default,
                        value: viewModel.isRefreshing
                    )
            }
            .buttonStyle(.borderless)
            .help("立即刷新（重新检测模型归因）")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - Banner

    private func bannerView(_ banner: ActionBanner) -> some View {
        HStack(spacing: 6) {
            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 11))
            Text(banner.message)
                .font(.system(size: 11))
                .lineLimit(2)
            Spacer()
        }
        .foregroundStyle(banner.isError ? Color.red : Color.green)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background((banner.isError ? Color.red : Color.green).opacity(0.1))
    }

    // MARK: - Memory Card

    private var memoryCardSection: some View {
        let mem = viewModel.memorySummary
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(ByteFormatter.formatGB(mem.usedBytes))
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("/ \(ByteFormatter.formatGB(mem.totalBytes))")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Text(ByteFormatter.formatPercent(mem.usedRatio))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(pressureColor(mem.pressureLevel))
                    .monospacedDigit()
            }

            memoryStackedBar(mem)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), alignment: .leading),
                    GridItem(.flexible(), alignment: .leading),
                    GridItem(.flexible(), alignment: .leading)
                ],
                spacing: 6
            ) {
                metricCell(title: "App 内存", value: ByteFormatter.formatGB(mem.appBytes), dot: .blue)
                metricCell(title: "联动 Wired", value: ByteFormatter.formatGB(mem.wiredBytes), dot: .orange)
                metricCell(title: "已压缩", value: ByteFormatter.formatGB(mem.compressedBytes), dot: .purple)
                metricCell(title: "Active", value: ByteFormatter.formatGB(mem.activeBytes), dot: nil)
                metricCell(title: "文件缓存", value: ByteFormatter.formatGB(mem.cachedBytes), dot: .teal)
                metricCell(title: "可用余量", value: ByteFormatter.formatGB(mem.availableBytes), dot: .green)
            }

            HStack {
                Text("Swap：\(ByteFormatter.formatGB(mem.swap.usedBytes)) / \(ByteFormatter.formatGB(mem.swap.totalBytes))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                if let gpuMem = viewModel.snapshot?.gpu?.inUseSystemMemoryBytes, gpuMem > 0 {
                    Text("GPU 占用：\(ByteFormatter.formatGB(gpuMem))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func memoryStackedBar(_ mem: SystemMemorySnapshot) -> some View {
        let total = max(Double(mem.totalBytes), 1)
        let appW = Double(mem.appBytes) / total
        let wiredW = Double(mem.wiredBytes) / total
        let compW = Double(mem.compressedBytes) / total
        let cachedW = min(max(0, 1.0 - appW - wiredW - compW), Double(mem.cachedBytes) / total)

        return GeometryReader { geo in
            HStack(spacing: 1) {
                Rectangle().fill(Color.blue.opacity(0.85))
                    .frame(width: max(0, geo.size.width * appW))
                Rectangle().fill(Color.orange.opacity(0.85))
                    .frame(width: max(0, geo.size.width * wiredW))
                Rectangle().fill(Color.purple.opacity(0.85))
                    .frame(width: max(0, geo.size.width * compW))
                Rectangle().fill(Color.teal.opacity(0.45))
                    .frame(width: max(0, geo.size.width * cachedW))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .frame(height: 8)
    }

    private func metricCell(title: String, value: String, dot: Color?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if let dot {
                    Circle().fill(dot).frame(width: 6, height: 6)
                }
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
        }
    }

    // MARK: - Active Local Models

    private func activeModelsSection(items: [ProcessWithAttribution]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "sparkles")
                    .font(.system(size: 11))
                    .foregroundStyle(.purple)
                Text("本地 AI 模型与推理进程")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("\(items.count) 个")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            ForEach(items) { item in
                aiModelCard(item)
            }
        }
    }

    private func aiModelCard(_ item: ProcessWithAttribution) -> some View {
        let proc = item.process
        let attr = item.attribution

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(attr?.displayTitle ?? "未识别具体模型")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if let cat = item.effectiveAICategory {
                            badge(cat.displayName, color: .purple)
                        }
                    }

                    HStack(spacing: 6) {
                        Text("\(proc.name) · PID \(proc.pid)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()

                        if let quant = attr?.quantization {
                            badge(quant, color: .indigo)
                        }
                        if let param = attr?.parameterSize {
                            badge(param, color: .blue)
                        }
                        if let ctx = attr?.contextLength {
                            badge("ctx \(formatContext(ctx))", color: .teal)
                        }
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(ByteFormatter.formatAuto(proc.physFootprintBytes))
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                    Text(ByteFormatter.formatPercent(proc.memoryRatio))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            // Evidence + live metrics row
            HStack(spacing: 6) {
                if let attr {
                    badge(attr.confidence.label, color: confidenceColor(attr.confidence))
                    Text(attr.primaryEvidenceLabel)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if let metrics = attr?.metrics {
                    metricsPill(metrics)
                }
            }

            // Quick actions
            HStack(spacing: 8) {
                if let path = attr?.modelPath ?? attr?.modelName {
                    actionButton("复制模型", icon: "doc.on.doc") {
                        viewModel.copyToPasteboard(path, label: "模型标识")
                    }
                }
                actionButton("复制 PID", icon: "number") {
                    viewModel.copyToPasteboard("\(proc.pid)", label: "PID \(proc.pid)")
                }
                if let unloadName = attr?.ollamaUnloadName, let baseURL = attr?.ollamaBaseURL {
                    actionButton("卸载模型", icon: "eject", tint: .orange) {
                        Task { await viewModel.unloadOllamaModel(name: unloadName, baseURL: baseURL) }
                    }
                }
                Spacer()
                actionButton("结束", icon: "xmark.circle", tint: .red) {
                    viewModel.confirmAndTerminate(item: item)
                }
            }
        }
        .padding(9)
        .background(Color.purple.opacity(0.07))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.purple.opacity(0.2), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Top 10 Processes

    private var topProcessesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("高内存进程 Top 10")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("按物理 Footprint 排序")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            if let items = viewModel.snapshot?.topProcesses, !items.isEmpty {
                VStack(spacing: 4) {
                    ForEach(items) { item in
                        processRow(item)
                    }
                }
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在采集进程数据…")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }
        }
    }

    private func processRow(_ item: ProcessWithAttribution) -> some View {
        let proc = item.process
        let attr = item.attribution
        let isExpanded = expandedPID == proc.pid

        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    expandedPID = isExpanded ? nil : proc.pid
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: item.isAIHighlighted ? "sparkles" : "app.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(item.isAIHighlighted ? Color.purple : Color.secondary)
                        .frame(width: 14)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(proc.name)
                                .font(.system(size: 12, weight: item.isAIHighlighted ? .semibold : .regular))
                                .lineLimit(1)
                            if let cat = item.effectiveAICategory {
                                badge(cat.displayName, color: .purple)
                            }
                            if let attr, attr.isIdentified {
                                Text(attr.displayTitle)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.purple)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }

                        Text("PID \(proc.pid)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 1) {
                        Text(ByteFormatter.formatAuto(proc.physFootprintBytes))
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                        Text(ByteFormatter.formatPercent(proc.memoryRatio))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                expandedProcessDetails(item)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(item.isAIHighlighted ? Color.purple.opacity(0.05) : Color.primary.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func expandedProcessDetails(_ item: ProcessWithAttribution) -> some View {
        let proc = item.process
        let attr = item.attribution

        return VStack(alignment: .leading, spacing: 6) {
            Divider()

            HStack(spacing: 12) {
                Text("Footprint: \(ByteFormatter.formatAuto(proc.physFootprintBytes))")
                Text("RSS: \(ByteFormatter.formatAuto(proc.residentBytes))")
                if let cpu = proc.cpuPercent {
                    Text(String(format: "CPU: %.1f%%", cpu))
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .monospacedDigit()

            if let attr {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text("模型归因：\(attr.displayTitle)")
                            .font(.system(size: 11, weight: .medium))
                        badge(attr.confidence.label, color: confidenceColor(attr.confidence))
                    }

                    ForEach(Array(attr.evidence.prefix(3).enumerated()), id: \.offset) { _, ev in
                        Text("· \(ev.source.rawValue)：\(ev.detail)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    if let cmd = attr.commandLineSummary, !cmd.isEmpty, !attr.isIdentified {
                        Text("命令摘要：\(cmd)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    if !attr.listeningPorts.isEmpty {
                        let ports = attr.listeningPorts.map(String.init).joined(separator: ", ")
                        Text("本地监听端口：\(ports)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            } else {
                Text("未触发模型深度归因（占用低于 500 MB 且非已知推理进程）")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                actionButton("复制 PID", icon: "number") {
                    viewModel.copyToPasteboard("\(proc.pid)", label: "PID \(proc.pid)")
                }
                if let path = attr?.modelPath ?? attr?.modelName {
                    actionButton("复制模型路径", icon: "doc.on.doc") {
                        viewModel.copyToPasteboard(path, label: "模型路径")
                    }
                }
                if let unloadName = attr?.ollamaUnloadName, let baseURL = attr?.ollamaBaseURL {
                    actionButton("卸载 Ollama", icon: "eject", tint: .orange) {
                        Task { await viewModel.unloadOllamaModel(name: unloadName, baseURL: baseURL) }
                    }
                }
                Spacer()
                actionButton("结束进程", icon: "xmark.circle", tint: .red) {
                    viewModel.confirmAndTerminate(item: item)
                }
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: 8) {
            if let diag = viewModel.snapshot?.diagnostics {
                Text(String(format: "%.0fms · 缓存命中 %d", diag.refreshDurationMs, diag.attributionCacheHits))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Spacer()

            Menu {
                ForEach(RefreshIntervalOption.allCases) { option in
                    Button {
                        viewModel.refreshOption = option
                    } label: {
                        if viewModel.refreshOption == option {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                Text("刷新：\(viewModel.refreshOption.label)")
                    .font(.system(size: 11))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Helpers

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func metricsPill(_ metrics: InferenceMetrics) -> some View {
        let text: String
        let color: Color
        if let tps = metrics.tokensPerSecond {
            text = String(format: "%.1f tok/s", tps)
            color = .green
        } else {
            text = metrics.activityState.label
            color = (metrics.activityState == .generating || metrics.activityState == .active) ? .green : .secondary
        }
        return Text(text)
            .font(.system(size: 10, weight: .medium))
            .monospacedDigit()
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func actionButton(_ title: String, icon: String, tint: Color = .primary, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 10))
                Text(title).font(.system(size: 10, weight: .medium))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(tint.opacity(0.1))
            .foregroundStyle(tint)
            .clipShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    private func pressureColor(_ level: MemoryPressureLevel) -> Color {
        switch level {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    private func confidenceColor(_ confidence: AttributionConfidence) -> Color {
        switch confidence {
        case .high: return .green
        case .medium: return .orange
        case .low: return .yellow
        case .unknown: return .secondary
        }
    }

    private func formatContext(_ ctx: Int) -> String {
        if ctx >= 1024 && ctx % 1024 == 0 {
            return "\(ctx / 1024)K"
        }
        return "\(ctx)"
    }
}
