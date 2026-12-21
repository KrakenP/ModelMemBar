# ModelMemBar

轻量、低功耗的 macOS 状态栏（Menu Bar）统一内存监控与本地大模型归因插件（Swift / SwiftUI `MenuBarExtra` 原生实现，零外部脚本运行时依赖）。

## 核心特性

- **贴近「活动监视器」的统一内存统计**：通过 `host_statistics64` + `sysctl` 原生读取 App 内存、Active、Wired、Compressed、Cached、Swap 及内核内存压力（绿 / 黄 / 红）。
- **Top 10 高内存进程**：基于 `proc_pid_rusage(RUSAGE_INFO_V4)` 读取真实物理占用 `ri_phys_footprint`（对比 RSS 不虚高），自动高亮 Ollama / llama.cpp / LM Studio / MLX / vLLM / Python AI 等推理进程。
- **分层模型归因引擎（带缓存与置信度）**：
  1. 命令行参数解析（`sysctl KERN_PROCARGS2`，自动脱敏 token/key）
  2. 打开权重文件与内存映射检查（`PROC_PIDLISTFDS` + `PROC_PIDREGIONPATHINFO`，识别 `.gguf` / `.safetensors` / `.mlmodelc` / Hugging Face 缓存 / Ollama blob + 本地 manifest）
  3. 本地回环推理 API 匹配（仅探测 `127.0.0.1`：Ollama `/api/ps`、OpenAI 兼容 `/v1/models`、llama.cpp `/props` `/slots` `/metrics`、vLLM `/metrics`）
  4. 诚实边界处理：无法确认具体模型时明确展示“未识别具体模型”与进程摘要，不猜测编造。
- **低功耗与免 sudo**：弹窗关闭时仅刷新 Mach 内存摘要（耗时 < 0.2ms）；归因结果按 `(PID, 启动时间)` 缓存；无权限的系统进程自动跳过。
- **实用快捷操作**：一键复制模型路径 / PID、Ollama 一键卸载（`keep_alive: 0`）、带二次确认与 PID 复用防误杀的安全结束进程。

## 构建与运行

```bash
# 1. 运行单元测试
cd ModelMemBar
swift test

# 2. 终端快速验证采集与归因（支持 --json）
swift run modelmem-cli
swift run modelmem-cli --json

# 3. 打包成原生状态栏 App（dist/ModelMemBar.app）
./scripts/build-app.sh
open dist/ModelMemBar.app
```

## 本地模拟后端验证

```bash
# 模拟 llama.cpp（暴露 /v1/models、/props、/metrics 45.2 tok/s 及 mmap .gguf 权重）
python3 scripts/mock_backends.py --mode llama-cpp --port 18080

# 模拟 Ollama（暴露 /api/ps 及 keep_alive=0 卸载接口）
python3 scripts/mock_backends.py --mode ollama --port 11434
```

## 扩展新的推理框架规则

实现 `Sources/ModelMemBarCore/Attribution/ModelAttributionProvider.swift` 中的 `ModelAttributionProvider` 协议，并注册到 `ModelAttributionEngine.defaultProviders(...)` 即可。

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
